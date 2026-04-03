# ZAM - ZINC Abstract Machine Compiler

A compiler for a subset of ML (Caml Light) targeting the ZINC Abstract Machine, written in Haskell with the original Caml Light runtime.

## Overview

This project implements a compiler that translates ML source code into bytecode for the Caml Light runtime system. It features:

- **Lexical Analysis**: Tokenizes ML source code (keywords, identifiers, operators)
- **Parsing**: Recursive descent parser with proper variable scoping and operator precedence
- **Code Generation**: Emits Caml Light-compatible bytecode
- **Runtime**: Uses the original Caml Light 0.75 bytecode interpreter

## Quick Start

### Build

```bash
cabal build
```

### Run Examples

```bash
# Run built-in test examples
cabal run zam
```

### Compile ML Source Files

```bash
# Compile and run a source file
cabal run zam factorial.ml
```

## Supported Language Features

- **Values**: Integer constants, variables
- **Arithmetic**: `+`, `-`, `*`, with proper precedence
- **Comparisons**: `<`, `<=`, `>`, `>=`, `=`
- **Conditionals**: `if` ... `then` ... `else`
- **Let bindings**: `let x = expr in expr`
- **Recursive functions**: `let rec f x = expr in expr`
- **Anonymous functions**: `fun x -> expr`
- **Function application**: `f arg`
- **C primitive calls**: `ccall name arity args...` (e.g., `ccall sys_time 0`, `ccall open_descriptor 1 1`)

## Example Programs

### Factorial
```ocaml
let rec fact n =
  if n <= 0 then 1
  else n * fact (n - 1)
in
fact 5
```

### Simple Arithmetic
```ocaml
let x = 1 in x + 2
```

### Functions
```ocaml
let add x y = x + y in add 3 4
```

## Project Structure

- `src/Lexer.hs` - Lexical analyzer
- `src/Parser.hs` - Recursive descent parser
- `src/ZAM.hs` - Lambda IR and compilation to ZAM instructions
- `src/Emit.hs` - Bytecode emission
- `runtime/` - Caml Light 0.75 bytecode interpreter
- `data/` - Example ML programs

## Example Programs

Ready-to-run example programs are in the `data/` directory:

| File | Description |
|------|-------------|
| `factorial.ml` | Recursive factorial function |
| `arith.ml` | Basic arithmetic with operator precedence |
| `ifelse.ml` | Conditional expression |
| `add.ml` | Two-argument function |
| `fun.ml` | Simple function definition |
| `power.ml` | Recursive power function (2^n) |
| `compare.ml` | Comparison operators |
| `time.ml` | C primitive call (sys_time) |

Run any example with:
```bash
cabal run zam data/factorial.ml
```

## Technical Details

The compiler follows the ZINC (ZINC Is Not Caml) abstract machine design:
- Arguments passed in a cache (return stack) for efficient tail calls
- Proper handling of recursive bindings using DUMMY/LET/CUR/UPDATE sequence
- Compatible with the original Caml Light runtime bytecode format
