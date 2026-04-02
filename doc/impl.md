# Implementation Notes: Debugging the ZAM Compiler

## Current Status (2026-04-02)

The ZAM compiler infrastructure is complete and generates bytecode. After multiple bug fixes, basic programs now work correctly:

| Example | Status | Notes |
|---------|--------|-------|
| `let x = 1 in x + 2` | ✅ Works | Basic let binding and arithmetic |
| `if 1 then 1 else 2` | ✅ Works | Integer as boolean condition |
| `factorial` (recursive) | ❌ Crashes | Recursive function with environment access |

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

## Remaining Issues

### Issue 5: Recursive Function (factorial) Still Crashes

**Symptoms:** The factorial example still segfaults at runtime.

**Generated Code Analysis:**
```
kphInit: [KLetRec1 1, KPushMark, KQuote 5, KPush, KAccess 0, KApply, KEndLet 1]
kphFcts: [KLabel 1, KGrab, KQuote 0, KPush, KAccess 0, KTest (PIntTest PTGt) 2, 
          KQuote 1, KReturn, 
          KLabel 2, KPushMark, KQuote 1, KPush, KAccess 0, PSubInt, KPush, KAccess 1, KApply, 
          KPush, KAccess 0, PMulInt, KReturn]
```

**Possible Causes:**

1. **Environment Access (`KAccess 1`):** The recursive call uses `KAccess 1` to get the function itself from the environment. In a recursive let, the function should be at environment position 0 (the first binding), not position 1.

2. **LetRec Environment Setup:** The `KLetRec1` instruction creates a dummy closure that needs to be updated. The environment structure might not match what the runtime expects.

3. **Stack Layout for APPLY:** When making the recursive call, the stack might not be set up correctly (missing PUSHMARK or argument order).

4. **Data Section:** The global data serialization might have issues with how recursive closures are represented.

**Debugging Strategy:**
1. Test a simpler recursive function: `let rec f x = x in f 5`
2. Check if the issue is specific to the factorial logic or all recursion
3. Add runtime debug output to trace the crash
4. Compare bytecode with the reference Caml Light compiler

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

### 3. Value Representation
- **Integers:** Tagged with LSB = 1, stored as `(n << 1) | 1`
- **Blocks:** Aligned pointers, LSB = 0
- **Atoms:** Statically allocated blocks with 0 fields

BRANCHIF/BRANCHIFNOT call `Tag_val()` which expects a block pointer, not an integer!

### 4. Function Compilation
In the ZAM:
- `GRAB` pops an argument from the stack into the environment
- `CLOSURE` creates a closure with current environment
- Function bodies MUST start with `GRAB` to get their argument

---

## File Modifications Summary

| File | Changes |
|------|---------|
| `src/Emit.hs` | Fixed `defineLabel` state management, fixed branch offset calculation |
| `src/ZAM.hs` | Fixed integer-to-boolean conversion in `LIfThenElse`, added `KGrab` in `compileRest` |

---

## Next Steps

1. **Fix recursive function handling** - Debug environment access for `KAccess` in recursive lets
2. **Test simpler recursion** - Verify `let rec f x = x in f 5` works
3. **Add more test cases** - Build a test suite of progressively complex programs
4. **Clean up warnings** - Remove unused imports and fix pattern match warnings
5. **Documentation** - Document the complete instruction set and compilation schemes
