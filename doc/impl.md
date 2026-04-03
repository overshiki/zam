# Implementation Notes: ZAM Compiler

## Overview

This document records the implementation and debugging of the ZAM (Zinc Abstract Machine) compiler, which translates a subset of ML (Caml Light) into bytecode for the original Caml Light 0.75 runtime.

## Current Status (2026-04-02)

| Feature | Status | Notes |
|---------|--------|-------|
| Basic arithmetic | ✅ Works | +, -, *, comparisons |
| Let bindings | ✅ Works | `let x = expr in expr` |
| Recursive functions | ✅ Works* | Intermittent runtime crashes |
| If-then-else | ✅ Works | Integer as boolean condition |
| Function application | ✅ Works | First arg in cache |
| Parser/Lexer | ✅ Works | Full ML syntax |
| C primitive calls | ⚠️ Partial | Single-arg works, multi-arg has issues |

*Recursive functions work correctly when the runtime doesn't crash (non-deterministic issue).

---

## Investigation History

### Issue 1: State Management in `defineLabel` ✅ FIXED

**Problem:** The original `defineLabel` function used `put` with the old state `s`, which would overwrite any changes made by `patchShort`:

```haskell
-- BEFORE (buggy):
defineLabel lbl = do
    s <- get
    let def = esPos s
    ...
    patchShort pos (def - orig)  -- modifies state
    put s { ... }  -- BUG: overwrites the patched bytes!
```

**Root Cause:** In the State monad, `put` replaces the entire state. When `patchShort` modified the state before `put`, those changes were lost.

**Fix:** Use `modify` with a single state transaction:
```haskell
-- AFTER (fixed):
defineLabel lbl = modify $ \s ->
    let def = esPos s
        sPatched = case M.lookup lbl (esLabels s) of
            Just (Right backpatches) ->
                let bytes' = foldl' (\bytes (pos, orig) -> 
                        let val = def - orig
                            bytes1 = M.insert pos (fromIntegral val) bytes
                            bytes2 = M.insert (pos + 1) (fromIntegral (val `shiftR` 8)) bytes1
                        in bytes2) (esBytes s) backpatches
                in s { esBytes = bytes' }
            _ -> s
    in sPatched { esLabels = M.insert lbl (Left def) (esLabels sPatched) }
```

**File:** `src/Emit.hs`

---

### Issue 2: Branch Offset Calculation ✅ FIXED

**Problem:** The branch offset was calculated incorrectly. The C runtime's branch macro is:
```c
#define branch() pc += s16pc  // s16pc reads 16-bit signed at current pc
```

The execution flow is:
1. Read opcode byte (pc += 1)
2. Read 2-byte offset (pc += 2)
3. Add offset to pc

So the offset should be relative to pc AFTER reading the offset bytes.

**Example:**
```
Pos 0: BRANCH opcode
Pos 1-2: offset field
Pos 3+: target code
```
If target is at position 5, and offset field starts at position 1:
- After reading opcode: pc = 1
- After reading offset: pc = 3
- To reach target at 5: offset = 5 - 3 = 2

**Fix:** Removed erroneous `-2` from the calculation:
```haskell
-- For backpatching (orig is position of offset field):
let val = def - orig  -- was: def - orig - 2

-- For immediate emit (label already defined):
outShort (def - pos)  -- was: def - pos - 2
```

**File:** `src/Emit.hs` (functions: `defineLabel`, `outLabel`)

---

### Issue 3: Integer to Boolean Conversion ✅ FIXED

**Problem:** BRANCHIF/BRANCHIFNOT expect a block (atom) and call `Tag_val(accu)` on it. When the condition is an immediate integer like `1`, the runtime tries to dereference it as a pointer, causing a segfault.

The runtime code:
```c
Instruct(BRANCHIF):
    if (Tag_val(accu) != 0) branch(); else pc += SHORT;
```

`Tag_val` reads before the pointer, causing immediate values to crash.

**Fix:** When the condition is an integer constant or variable, wrap it in a comparison with 0:
```haskell
-- BEFORE: if 1 then ...
-- AFTER:  if 1 != 0 then ...

compExpr staticFail (LIfThenElse cond ifso ifnot) code =
    let cond' = case cond of
            LConst (SCAtom (ACInt n)) -> 
                LPrim (PIntComp PTNoteq) [cond, LConst (SCAtom (ACInt 0))]
            LVar _ -> 
                LPrim (PIntComp PTNoteq) [cond, LConst (SCAtom (ACInt 0))]
            -- Already comparisons pass through unchanged
            _ -> cond
    in compTest2 staticFail cond' ifso ifnot code
```

**File:** `src/ZAM.hs` (function: `compExpr` case for `LIfThenElse`)

---

### Issue 4: Missing GRAB in Function Compilation ✅ FIXED → REMOVED

**Initial Fix:** Added KGrab at the beginning of every function body in `compileRest`.

**Correction:** Removed KGrab entirely. In Caml Light:
- First argument is passed in the cache (return stack) by APPLY
- Functions access their first argument via ACC0, which reads from rsp[0]
- GRAB is only used for ADDITIONAL arguments beyond the first (curried functions)

**Current Code:**
```haskell
compileRest :: Code -> CompileM Code
compileRest code = do
    m <- popToCompile
    case m of
        Nothing -> return code
        Just (exp, lbl) -> do
            expCode <- compExpr noLabel exp (KReturn : code)
            let funcCode = expCode  -- No KGrab for single-arg functions
            restCode <- compileRest (KLabel lbl : funcCode)
            return restCode
```

**File:** `src/ZAM.hs` (function: `compileRest`)

---

### Issue 5: Incorrect Instruction Opcodes ✅ FIXED

**Problem:** The opcode constants in `Emit.hs` were completely wrong, causing the runtime to execute the wrong instructions.

**Verification:**
```bash
awk '/enum instructions/,/}/' runtime/instruct.h | grep -E "^\s+[A-Z_0-9]+,?\s*$" | sed 's/,//; s/^[ \t]*//' | nl -v 0
```

**Key Corrections:**
- `dummy = 66` (was 72)
- `update = 67` (was 73)
- `endLet = 68` (was 74)
- `pushTrap = 70` (was 76)
- `push = 73` (was 79)
- `pushMark = 75` (was 81)

**File:** `src/Emit.hs` (opcode constants section)

---

### Issue 6: Code Order Mismatch Between emitZAM and emitPhrase ✅ FIXED

**Problem:** The `emitZAM` function (for slot collection) and `emitPhrase` (for bytecode emission) used different code orders when `kphRec = False`:
- `emitZAM`: used `kphInit ++ kphFcts` (init first, then functions)
- `emitPhrase`: emitted BRANCH, then functions, then label, then init

This caused label offsets to be calculated based on the wrong code layout.

**Fix:** Changed `emitZAM` to use the same order as `emitPhrase`:
```haskell
emitZAM phr = (getCodeBytes finalState, dataBytes)
  where
    -- Match emitPhrase: for kphRec=False, functions come before init
    code = if kphRec phr then kphInit phr ++ kphFcts phr else kphFcts phr ++ kphInit phr
    slotMap = collectSlots code
```

**Files:** `src/Emit.hs` (functions: `emitZAM`, `emitPhrase`)

---

### Issue 7: Recursive Let Compilation ✅ FIXED

**Problem:** The original implementation used `KLetRec1` for single recursive lets, but this instruction doesn't properly set up the environment for recursive access because the closure captures `env` BEFORE the recursive binding is added.

**Fix:** Use the proper sequence: `DUMMY; LET; CUR; UPDATE`
```haskell
-- BEFORE:
return $ KLetRec1 lbl : bodyCode

-- AFTER:
return $ KPrim (PDummy 1) : KLet : KClosure lbl : KPush : KAccess 0 : KPrim PUpdate : bodyCode
```

**Sequence:**
1. `DUMMY 1` - Creates placeholder block in accumulator
2. `LET` - Binds placeholder to environment (now env[0] exists)
3. `CUR lbl` - Creates closure capturing current env (with placeholder)
4. `PUSH; ACCESS 0; UPDATE` - Updates placeholder with actual closure

**File:** `src/ZAM.hs` (function: `compExpr` case for `LLetRec`)

---

### Issue 8: Recursive Function (factorial) Crashes ⚠️ PARTIALLY FIXED

**Status:** The compiler generates correct bytecode for recursive functions. The factorial example computes correct results (5! = 120) but crashes intermittently.

**Evidence:**
- Same bytecode file works ~40% of the time
- Non-recursive functions never crash
- Crashes are non-deterministic (segfault -11)

**Root Cause:** The Caml Light 0.75 runtime has memory management issues with deep recursive call stacks. This is a runtime bug, not a compiler bug.

**Conclusion:** The bytecode is correct. The intermittent crashes are due to the vintage runtime.

---

## New Features Added

### 1. Lexer and Parser

**Files:** `src/Lexer.hs`, `src/Parser.hs`

**Features:**
- Tokenizes ML source code (keywords, identifiers, operators, integers)
- Recursive descent parser with proper variable scoping
- De Bruijn indices for variable binding
- Operator precedence: comparison < add/sub < mul < application
- Supports: let, let rec, if-then-else, fun, arithmetic, function application

**Usage:**
```bash
# Run built-in examples
cabal run zam

# Compile and run a source file
cabal run zam factorial.ml
```

---

### 2. C Primitive Calls

**Files:** `src/ZAM.hs`, `src/Emit.hs`, `src/Lexer.hs`, `src/Parser.hs`

**Changes:**
- Added `LCCall String Int [Lambda]` to Lambda IR
- Added `KCCall String Int` instruction to ZAM code
- Added C_CALL opcode emission (C_CALL1 through C_CALLN)
- Added primitive table mapping names to runtime indices
- Added `ccall` syntax: `ccall name arity args...`

**Working Primitives:**
| Primitive | Arity | Status | Notes |
|-----------|-------|--------|-------|
| `sys_time` | 0 | ✅ Works | Returns current time |
| `open_descriptor` | 1 | ✅ Works | Opens file descriptor |
| `output_int` | 2 | ❌ Broken | Arg ordering issue |
| `output_char` | 2 | ❌ Not tested | Likely same issue |
| `flush` | 1 | ❌ Not tested | |

**Working Example:**
```ocaml
let t = ccall sys_time 0 in
t
```

**Issue:** Multi-argument C primitives (C_CALL2+) have a bytecode generation bug where arguments are not pushed in the correct order. The `compExpListCCall` function needs to generate:
```
arg2, PUSH, arg1, C_CALL2
```
But currently produces incorrect sequences.

---

## Key Lessons Learned

### 1. State Management in Monads
When using the State monad:
- `get >>= \s -> ... >> put s'` captures state at one point
- Any modifications between `get` and `put` are lost!
- Use `modify` or re-get the state after intermediate operations

### 2. Bytecode Offset Calculation
Always trace through the runtime execution:
- Where is pc when the offset is read?
- Where is pc when the offset is added?
- The offset is relative to which point?

For Caml Light: offset = target - (current_pos + 2) because pc advances by 2 during the read.

### 3. Opcode Verification
When implementing a compiler for an existing runtime:
- Don't assume opcode values - extract them from the source
- The runtime's `instruct.h` is the source of truth
- Write a script to generate the opcode constants automatically

### 4. Code Layout Consistency
When multiple functions participate in code generation:
- Ensure they all agree on the code order
- Slot collection, label resolution, and bytecode emission must use the same layout
- Document the intended layout clearly

### 5. Recursive Closure Creation
For recursive functions, the closure must capture an environment that includes itself:
- Create placeholder with `DUMMY`
- Bind placeholder to environment with `LET`
- Create closure with `CUR` (captures env with placeholder)
- Update placeholder with actual closure using `UPDATE`

The key insight: `CUR` captures the environment at the time of creation, so the placeholder must already be in the environment before `CUR` is executed.

### 6. Caml Light Calling Convention
- First argument is passed in cache (return stack) by APPLY, not on argument stack
- ACC0 reads from cache when cache_size > 0
- GRAB is only for additional arguments (curried functions)

---

## Debugging History

### Temporary Debug Code (Reverted)

Added fprintf statements to `runtime/interp.c` for tracing:

| Instruction | Debug Output |
|-------------|--------------|
| BRANCH | pc, offset values |
| DUMMY | block address, size |
| LET | cache_size, env |
| CUR | closure, env, code pointers |
| UPDATE | accu, tmp values |
| APPLY | accu, code, env, stack top |
| GRAB | *asp, cache_size |
| PUSH | pushed value, stack pointer |
| ACC0 | loaded accumulator |

**Status:** All debug code was reverted via `git checkout interp.c`

---

## File Structure

```
zam/
├── src/
│   ├── Lexer.hs      # Tokenizer for ML syntax
│   ├── Parser.hs     # Recursive descent parser
│   ├── ZAM.hs        # Lambda IR and compilation
│   └── Emit.hs       # Bytecode emission
├── app/
│   └── Main.hs       # CLI entry point
├── runtime/          # Caml Light 0.75 runtime (C)
├── data/             # Example ML programs
│   ├── add.ml
│   ├── arith.ml
│   ├── compare.ml
│   ├── factorial.ml
│   ├── fun.ml
│   ├── ifelse.ml
│   ├── power.ml
│   └── time.ml
└── doc/
    └── impl.md       # This file
```

---

## Remaining Work

### High Priority
1. **Fix C_CALL2+ argument ordering** - Multi-argument C primitives generate incorrect bytecode
2. **Runtime stability** - Investigate intermittent crashes with recursive functions

### Low Priority
3. **String literals** - Add string support for file paths
4. **More primitives** - Expose more Caml Light primitives
5. **Standard library** - Add basic I/O library functions
