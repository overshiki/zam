# ZAM Compiler Implementation Log

## Overview
This document records the changes made to fix the ZAM (Zinc Abstract Machine) compiler and runtime to support recursive let bindings (let rec) and proper function calls.

## Changes Made

### 1. Fixed Opcode Values (Emit.hs)
**Reason**: The bytecode opcodes in Emit.hs didn't match the Caml Light runtime's instruct.h, causing instruction misinterpretation.

**Changes**:
- `letRec1 = 65` (was 71)
- `dummy = 66` (was 72) 
- `update = 67` (was 73)
- `endLet = 68` (was 74)
- `endLet1 = 69` (was 75)
- `pushTrap = 70` (was 76)
- `raise = 71` (was 77)
- `popTrap = 72` (was 78)
- `push = 73` (was 79)
- `pop = 74` (was 80)
- `pushMark = 75` (was 81)

**Root Cause**: Initially added 6 to each opcode incorrectly, then fixed to match runtime/instruct.h enum values.

### 2. Fixed Branch Offset Calculation (Emit.hs)
**Reason**: The interpreter's `branch()` macro adds the offset directly to pc without first advancing past the offset bytes.

**Changes**:
- In `defineLabel`: Changed `val = def - orig - 2` to `val = def - orig`
- In `outLabel`: Changed `outShort (def - pos - 2)` to `outShort (def - pos)`

**Technical Detail**: The interpreter does `pc += s16pc` where pc points to the offset bytes, not after them.

### 3. Fixed Recursive Let Compilation (ZAM.hs)
**Reason**: The original KLetRec1 instruction didn't properly set up the recursive binding.

**Changes**: Replaced `KLetRec1` with the correct sequence:
```haskell
-- DUMMY creates placeholder -> LET binds to env -> CUR creates closure -> UPDATE updates placeholder
return $ KPrim (PDummy 1) : KLet : KClosure lbl : KPush : KAccess 0 : KPrim PUpdate : bodyCode
```

**Sequence**:
1. `DUMMY 1` - Creates a placeholder block
2. `LET` - Binds the block to environment
3. `CUR lbl` - Creates closure pointing to function code
4. `PUSH` - Pushes closure onto stack
5. `ACC0` - Loads the block from environment
6. `UPDATE` - Copies closure into the block
7. `bodyCode` - Executes body with recursive binding available

### 4. Removed KGrab from Function Compilation (ZAM.hs)
**Reason**: In Caml Light, the first argument is passed in the cache (return stack) by APPLY, not on the argument stack.

**Changes**: 
```haskell
-- OLD (wrong):
let funcCode = KGrab : expCode

-- NEW (correct):
let funcCode = expCode  -- No KGrab, first argument accessed via cache (rsp)
```

**Technical Detail**: 
- `APPLY` instruction moves the argument from asp to rsp and sets cache_size=1
- Functions access their first argument via ACC0 which reads from rsp[0] when cache_size > 0
- `GRAB` is only used for ADDITIONAL arguments beyond the first (curried functions)

### 5. Fixed State Management in defineLabel (Emit.hs)
**Reason**: The original code used `put` which overwrote the entire state, losing patched bytes.

**Changes**: Changed from `put` to `modify` in defineLabel to preserve patched branch offsets.

## Temporary Debugging Changes (Reverted)

Added debug fprintf statements to runtime/interp.c for tracing execution:

1. **BRANCH instruction**: Printed pc and offset values
2. **DUMMY instruction**: Printed created block address and size
3. **LET instruction**: Printed cache_size and env
4. **CUR instruction**: Printed closure, env, and code pointers
5. **UPDATE instruction**: Printed accu and tmp values
6. **APPLY instruction**: Printed accu, code, env, and stack top
7. **GRAB instruction**: Printed *asp and cache_size
8. **PUSH instruction**: Printed pushed value and stack pointer
9. **ACC0 instruction**: Printed loaded accumulator value
10. **PUSHMARK instruction**: Printed stack state before/after

**Status**: All debug code has been reverted via `git checkout interp.c`

## Key Insights

### Caml Light Calling Convention
1. **First argument**: Passed in cache (rsp) via APPLY, accessed via ACC0
2. **Additional arguments**: Passed on argument stack (asp), grabbed via GRAB
3. **Partial applications**: GRAB creates closures when *asp == MARK

### Bytecode Layout
- Code section comes first in the .byt file
- Functions are placed before init code (with BRANCH to skip over them)
- Recursive functions use DUMMY/LET/CUR/UPDATE sequence for self-reference

## 6. Added Lexer and Parser (Issue 8)
**Reason**: The compiler previously only worked with hardcoded AST values. To make it usable, we need to parse actual ML source files.

**Changes**:
- Created `Lexer.hs` - Tokenizes ML source code (keywords, identifiers, operators, integers)
- Created `Parser.hs` - Recursive descent parser with proper variable scoping
  - Supports let/let rec, if-then-else, functions (fun), application
  - Operator precedence: comparison < addition/subtraction < multiplication < application
  - Proper variable binding with De Bruijn indices
- Updated `Main.hs` to accept source files as command-line arguments

**Usage**:
```bash
# Run built-in examples
cabal run zam

# Compile and run a source file
cabal run zam factorial.ml
```

## Current Status
- Factorial example now computes 5! = 120 correctly
- All basic examples (example1, example2) work
- Recursive let bindings properly create self-referential closures
- Can compile ML source files from command line
- Parser supports: let, let rec, if-then-else, fun, arithmetic operators, function application
