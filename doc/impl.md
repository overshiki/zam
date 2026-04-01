# Implementation Summary

## Overview

This is a Haskell implementation of the ZINC Abstract Machine (ZAM) compiler targeting the original Caml Light runtime. The compiler transforms a Lambda intermediate representation into ZAM bytecode that can be executed by the `camlrun` executable.

## Architecture

### 1. Lambda IR (`Types.hs`)

The source language is a lambda calculus with:
- **Variables**: `LVar Id`
- **Constants**: `LConst Const` (integers, strings, floats)
- **Function application**: `LApply Lambda [Lambda]`
- **Abstractions**: `LFunction (Id, [Id]) Lambda` with parameter list
- **Let bindings**: `LLet RecFlag [(Id, Lambda)] Lambda`
- **Conditionals**: `LCond Lambda Lambda Lambda`
- **Pattern matching**: `LSwitch Lambda [(Const, Lambda)] (Maybe Lambda)`
- **Records/Arrays**: `LPrim Prim [Lambda]` for construction and access

### 2. ZAM Instructions (`Types.hs`)

The target language uses stack-based instructions:

**Stack Operations:**
- `KQuote Const` - Push constant onto stack
- `KGet LocalVar` - Load local variable (ACC)
- `KPush` - Push accumulator to stack
- `KGrab` - Pop argument from stack (for currying)
- `KReturn` - Return from function

**Application:**
- `KApply` - Non-tail call application
- `KTermApply` - Tail call application
- `KPushMark` - Push application mark

**Environment/Global Access:**
- `KGetGlobal GlobalVar` - Load global variable
- `KSetGlobal Id` - Store to global

**Control Flow:**
- `KLabel Label` - Branch target
- `KBranch Label` - Unconditional jump
- `KBranchIf Label` - Conditional jump
- `KTest2 TestOp` - Comparison with implicit branch
- `KStop` - Program termination

**Closures:**
- `KClosure Label` - Create closure at label

### 3. Compilation Schemes (`ZAM.hs`)

The compiler implements the compilation schemes from `doc/zinc.md`:

**Core Compilation (`compExpr`):**
```haskell
compExpr :: Label -> Lambda -> Code -> CompileM Code
```
Compiles a Lambda expression with:
- `staticFail`: Label for pattern match failure
- Tail-call detection via `isReturn`
- Proper environment management

**Key Compilation Rules:**

1. **Variables**: `compExpr sf (LVar x) k = return $ KGet (LocalVar x) : k`

2. **Constants**: `compExpr sf (LConst c) k = return $ KQuote c : k`

3. **Application** (with tail-call optimization):
   - Non-tail: `push mark → compile args (push) → compile body (apply) → k`
   - Tail: `compile args (push) → compile body (termapply) → return`

4. **Let Bindings**: Compile bindings with `KGrab` for functions, then body

5. **Conditionals**: Compile test with branch to else, compile then/else branches

6. **Pattern Matching**: Decision tree compilation with shared fail branches

**Expression List Compilation (`compExpList`):**
Compiles arguments right-to-left (stack order), pushing each result.

**Comparison Compilation:**
```haskell
compTest2 :: TestOp -> Lambda -> Lambda -> Label -> Label -> Code -> CompileM Code
```
Generates comparison code with branch fusion - if both branches are returns, generates a single test-return instruction.

### 4. Bytecode Emission (`Emit.hs`)

**Opcode Mapping (from `opcodes.ml`):**
| ZAM Instruction | Opcode | Encoding |
|-----------------|--------|----------|
| CONSTBYTE | 0 | 1 byte operand |
| CONSTSHORT | 1 | 2 byte operand |
| GETGLOBAL | 2 | 2 byte slot |
| SETGLOBAL | 3 | 2 byte slot |
| CUR | 4 | 2 byte offset |
| APPLY | 5 | 1 byte nargs |
| RETURN | 6 | 1 byte nlocals |
| MAKEBLOCK | 7 | tag + size |
| GETFIELD | 9 | 1 byte index |
| VECTLENGTH | 10 | - |
| GETVECTITEM | 11 | - |
| SETVECTITEM | 12 | - |
| BRANCH | 17 | 2 byte offset |
| BRANCHIF | 18 | 2 byte offset |
| PUSH | 19 | - |
| POPBRANCHIFNOT | 20 | - |
| ATOM0 | 23 | - |
| ADDINT | 43 | - |
| SUBINT | 45 | - |
| MULINT | 46 | - |
| DIVINT | 47 | - |
| EQ | 51 | - |
| NEQ | 52 | - |
| LTINT | 53 | - |
| LEINT | 54 | - |
| GTINT | 55 | - |
| GEINT | 56 | - |
| STOP | 63 | - |

**Label Resolution:**
```haskell
type LabelTable = M.Map Label Int  -- Label -> code offset
```
- First pass: collect label positions
- Second pass: resolve forward/backward references
- Backpatching for branches with relative offsets

**Slot Map:**
```haskell
data SlotMap = SlotMap {
    smGlobals :: M.Map Id Int,     -- global variable -> slot index
    smConstants :: M.Map Const Int -- constant -> slot index
}
```
Collected in pre-pass to assign indices for GETGLOBAL/SETGLOBAL.

### 5. Global Data Serialization

Uses the Caml Light "fast extern" format:

```
Magic (4 bytes): 0x8495a6bc  -- Little_endian_64_magic_number
Header (4 bytes): whsize (words in header + data)
Object header (8 bytes): wosize + tag
Data (variable): object content
```

For a block with 1 field containing `Val_long 0`:
- Magic: `84 95 a6 bc`
- WHSize: `00 00 00 02` (2 words)
- Header: `00 04 00 00 00 00 00 00` (size=1, tag=0)
- Value: `01 00 00 00 00 00 00 00` (Val_long 0 = 1)

### 6. Executable File Format

```
+------------------+
| Code Section     |  <- ZAM instructions
+------------------+
| Data Section     |  <- Global data in intern format
+------------------+
| Trailer (20 bytes)
+------------------+
  - code_size (4 bytes, big-endian)
  - data_size (4 bytes, big-endian)
  - symbol_size (4 bytes, big-endian) - always 0
  - debug_size (4 bytes, big-endian) - always 0
  - magic "CL07" (4 bytes)
```

### 7. Compilation Pipeline

```
Lambda AST
    |
    v
[ collectSlots ] ---> SlotMap (globals, constants)
    |
    v
[ compExpr ] -------> ZAM Instructions (with labels)
    |
    v
[ emitPhrase ] -----> Relocated bytecode (label resolution)
    |
    v
[ serialize ] ------> Code bytes + Data bytes
    |
    v
[ writeFile ] ------> .byt file with trailer
```

## Key Algorithms

### Tail Call Detection
```haskell
isReturn :: Code -> Bool
isReturn (KReturn : _) = True
isReturn (KLabel _ : c) = isReturn c  -- skip labels
isReturn _ = False
```
Used to choose between `KApply` (non-tail) and `KTermApply` (tail).

### Label Backpatching
1. Emit placeholder offset (0) for branches
2. Record label position when encountered
3. After all code emitted, calculate relative offsets
4. Patch branch instructions with correct offsets

### Decision Tree Compilation
Pattern matching compiles to nested tests with shared failure branches:
```haskell
compTests :: [Test] -> Lambda -> Lambda -> Label -> Code -> CompileM Code
```
Generates efficient code without redundant tests via shared static failure labels.

## Type System

**Monadic Compilation:**
```haskell
type CompileM = StateT CompilerState (Writer [String])
```
- State: Label counter
- Writer: Compilation trace for debugging

**State Management:**
```haskell
data CompilerState = CS { csNextLabel :: Int }
```

## Testing

Example Lambda expressions in `Main.hs`:
- `example1`: `let x = 1 in x + 2` -- basic arithmetic
- `example2`: `let rec fact n = if n <= 1 then 1 else n * fact(n-1) in fact 5` -- recursion

Current output: Bytecode files are generated but crash the runtime with SIGSEGV.

## References

- `doc/zinc.md` - The ZINC experiment paper (compilation schemes)
- `ref/cl75/src/runtime/intern.c` - Caml Light data format
- `ref/cl75/src/linker/opcodes.ml` - Bytecode opcode definitions
- `ref/cl75/src/runtime/instruct.h` - Runtime instruction definitions
