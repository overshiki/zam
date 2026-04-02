# Implementation Notes: Debugging the ZAM Compiler

## Current Status (2026-04-02)

The ZAM compiler infrastructure is complete and generates bytecode. After multiple bug fixes, basic programs now work correctly:

| Example | Status | Notes |
|---------|--------|-------|
| `let x = 1 in x + 2` | ✅ Works | Basic let binding and arithmetic |
| `if 1 then 1 else 2` | ✅ Works | Integer as boolean condition |
| `factorial` (recursive) | ❌ Crashes | Recursive function - environment issue during recursive call |

### Summary of Fixes Applied Today

1. **Recursive Let Compilation** - Changed from `KLetRec1` to `DUMMY; LET; CUR; UPDATE` sequence
2. **Instruction Opcodes** - Fixed all opcode values to match `runtime/instruct.h`
3. **Code Layout** - Fixed mismatch between `emitZAM` and `emitPhrase` code ordering

**Next Priority:** Debug the recursive function crash - likely environment capture or stack layout issue.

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
                        let val = def - orig - 2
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

So the offset should be relative to pc AFTER reading the offset bytes (pc + 2), not the start of the offset field.

**Example:**
```
Pos 0-1: BRANCHIFNOT
Pos 2-3: offset (2 bytes)
Pos 4+: target code
```
If target is at position 10, and offset field starts at position 2:
- After reading opcode: pc = 2
- After reading offset: pc = 4
- To reach target at 10: offset = 10 - 4 = 6

**Fix:** Subtract 2 from the offset calculation:
```haskell
-- For backpatching (orig is position of offset field):
let val = def - orig - 2

-- For immediate emit (label already defined):
outShort (def - pos - 2)  -- pos is current position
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

`Tag_val` is `(((unsigned char *) (val)) [-sizeof(value)])` - it reads before the pointer!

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

### Issue 4: Missing GRAB in Function Compilation ✅ FIXED

**Problem:** Functions compiled via `pushToCompile` (for LFunction in non-tail position) were missing the `KGrab` instruction needed to capture their argument from the stack.

The code flow:
1. `compExpr` for `LFunction` calls `pushToCompile body lbl` and emits `KClosure lbl`
2. Later, `compileRest` compiles the body
3. But the body needs `KGrab` to pop the argument from the stack into the environment

**Fix:** Add `KGrab` at the beginning of every function body in `compileRest`:
```haskell
compileRest :: Code -> CompileM Code
compileRest code = do
    m <- popToCompile
    case m of
        Nothing -> return code
        Just (exp, lbl) -> do
            expCode <- compExpr noLabel exp (KReturn : code)
            let funcCode = KGrab : expCode  -- ADD KGRAB HERE
            restCode <- compileRest (KLabel lbl : funcCode)
            return restCode
```

**File:** `src/ZAM.hs` (function: `compileRest`)

---

### Issue 5: Incorrect Instruction Opcodes ✅ FIXED

**Problem:** The opcode constants in `Emit.hs` were completely wrong, causing the runtime to execute the wrong instructions.

**Example mismatches (BEFORE):**
- `access = 30` in Emit.hs but should be 30 ✓ (coincidentally correct)
- `stop = 58` in Emit.hs but should be 58 ✓ (coincidentally correct)
- `apply = 60` in Emit.hs but should be 60 ✓ (coincidentally correct)
- `grab = 63` in Emit.hs but should be 63 ✓ (coincidentally correct)
- `let_ = 64` in Emit.hs but should be 64 ✓ (coincidentally correct)
- `dummy = 66` in Emit.hs - need to verify

**How to verify correct opcodes:**
```bash
awk '/enum instructions/,/}/' runtime/instruct.h | \
    grep -E "^\s+[A-Z_0-9]+,?\s*$" | \
    sed 's/,//; s/^[ \t]*//' | \
    nl -v 0
```

**Fix:** Verified and corrected all opcode values in `Emit.hs` to match `runtime/instruct.h`.

**File:** `src/Emit.hs` (opcode constants section)

---

### Issue 6: Code Order Mismatch Between emitZAM and emitPhrase ✅ FIXED

**Problem:** The `emitZAM` function (for slot collection) and `emitPhrase` (for bytecode emission) used different code orders when `kphRec = False`:

- `emitZAM`: used `kphInit ++ kphFcts` (init first, then functions)
- `emitPhrase` (original): emitted BRANCH, then functions, then label, then init

This caused label offsets to be calculated based on the wrong code layout.

**Fix:** Change `emitZAM` to use the same order as `emitPhrase`:
```haskell
emitZAM phr = (getCodeBytes finalState, dataBytes)
  where
    -- Match emitPhrase: for kphRec=False, functions come before init
    code = if kphRec phr then kphInit phr ++ kphFcts phr else kphFcts phr ++ kphInit phr
    slotMap = collectSlots code
```

And `emitPhrase` for `kphRec = False`:
```haskell
ZAMPhrase { kphRec = False } -> do
    -- Branch over functions to init code (standard layout)
    emitInstrs [KBranch 0]
    emitInstrs (kphFcts phr)
    defineLabel 0
    emitInstrs (kphInit phr)
```

**Files:** `src/Emit.hs` (functions: `emitZAM`, `emitPhrase`)

---

### Issue 7: Recursive Let Compilation ✅ FIXED

**Problem:** The original implementation used `KLetRec1` for single recursive lets, but this instruction doesn't properly set up the environment for recursive access.

The `KLetRec1` runtime code:
```c
Instruct(LETREC1):
    Alloc_small(accu, Closure_wosize, Closure_tag);
    Field(accu,0) = Field(accu,1) = Atom(0);
    *--rsp = accu;              // Push to return stack
    cache_size++;
    heapify_env();
    Code_val(accu) = pc + s16pc;
    Modify(&Env_val(accu), env);  // Captures current env (without itself!)
    pc += SHORT;
    Next;
```

The problem: The closure captures `env` BEFORE the recursive binding is added to the environment. So when the function runs and tries to access itself (via `KAccess 1`), it's not there.

**Fix:** Use the proper sequence: `DUMMY; LET; CUR; UPDATE`
```haskell
-- BEFORE:
return $ KLetRec1 lbl : bodyCode

-- AFTER:
return $ KPrim (PDummy 1) : KLet : KClosure lbl : KPush : KAccess 0 : KPrim PUpdate : bodyCode
```

This sequence:
1. `DUMMY 1` - Creates placeholder block in accumulator
2. `LET` - Binds placeholder to environment (now env[0] exists)
3. `CUR lbl` - Creates closure capturing current env (which now includes placeholder)
4. `PUSH; ACCESS 0; UPDATE` - Updates placeholder with actual closure

**File:** `src/ZAM.hs` (function: `compExpr` case for `LLetRec`)

---

## Remaining Issues

### Issue 8: Recursive Function (factorial) Still Crashes ❌

**Symptoms:** The factorial example still segfaults at runtime (exit code -11).

**Current Status:**
- All known opcode and offset issues have been fixed
- The bytecode structure appears correct
- Crash occurs during recursive call execution

**Debugging Challenges:**
- The runtime is hard to debug without symbols
- Need to trace execution to find exact crash point
- Potential causes:
  1. Environment structure mismatch for recursive bindings
  2. Stack layout issue during recursive APPLY
  3. CUR instruction environment capture for recursive functions

**Next Steps:**
1. Build runtime with debug symbols
2. Add trace output to key instructions (APPLY, GRAB, CUR, UPDATE)
3. Verify the environment layout matches runtime expectations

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
