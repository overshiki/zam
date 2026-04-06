# ZAM - ZINC Abstract Machine Compiler

A compiler for a subset of ML (Caml Light) targeting the ZINC Abstract Machine, written in Haskell with the original Caml Light runtime.

## Overview

This project implements a compiler that translates ML source code into bytecode for the Caml Light runtime system. It features:

- **Lexical Analysis**: Tokenizes ML source code (keywords, identifiers, operators)
- **Parsing**: Recursive descent parser with proper variable scoping and operator precedence
- **Code Generation**: Emits Caml Light-compatible bytecode
- **Runtime**: Uses the original Caml Light 0.75 bytecode interpreter
- **Verification**: Differential testing infrastructure comparing Haskell model vs C runtime

### Background: The ZINC Abstract Machine

This project is built on the foundation of the **ZINC Abstract Machine** (ZINC Is Not Caml), described in Xavier Leroy's seminal paper. For a comprehensive introduction to the ZINC ideology, design principles, and execution model, see:

📄 **[doc/zinc.md](doc/zinc.md)** - *The ZINC Abstract Machine: A Portable Runtime System for ML*

This document explains the core concepts behind the ZAM architecture, including:
- The stack-based execution model with argument and return stacks
- The environment model for closures and variable binding
- The instruction set design philosophy
- The compilation scheme from ML to ZAM bytecode

### Key Achievement 1: Renaissance of Caml Light 0.75 Heritage

This project **connects a modern Haskell bytecode compiler to the original Caml Light 0.75 (CL75) runtime**, breathing new life into this historically significant piece of functional programming heritage.

**Why This Matters:**
- **Educational Platform**: Provides a complete, working implementation of the ZINC (ZINC Is Not Caml) abstract machine for students and researchers to study
- **Research Vehicle**: Creates a new platform for experiments on the classic ZAM architecture—exploring optimizations, extensions, or alternative implementations
- **Historical Preservation**: Keeps the CL75 runtime accessible and usable with modern tooling

**What We Built:**
- A complete ML-to-bytecode compiler in Haskell targeting the original CL75 runtime
- Full compatibility with the vintage Caml Light 0.75 bytecode format
- Support for arithmetic, conditionals, let-bindings, recursive functions, and C primitive calls

### Key Achievement 2: Verified Compiler via Differential Testing

To ensure our compiler generates **correct bytecode**, we built a **complete Haskell implementation of the ZAM bytecode interpreter** and verified it through differential testing against the original C runtime.

**The Challenge:** The vintage Caml Light 0.75 runtime occasionally crashes with recursive functions (segfaults), making it hard to determine if crashes are due to our compiler generating wrong bytecode or the runtime's memory issues.

**The Solution:** We implemented a clean-room Haskell interpreter that follows the same ZAM semantics but without the C runtime's memory management issues. By running identical bytecode through both interpreters and comparing execution traces, we can:
- Verify our compiler generates correct bytecode
- Find bugs in our understanding of ZAM semantics
- Distinguish compiler bugs from runtime stability issues

**Result:** Successfully identified and fixed 5+ bugs, achieving 100% trace match on all test cases including recursive factorial. The Haskell runtime model is now a reliable reference implementation for ZAM semantics.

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
cabal run zam data/factorial.ml
```

### Run Differential Tests

```bash
# Verify compiler correctness by comparing Haskell model vs C runtime
test-suite/run-diff-test.sh data/factorial.ml.byt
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
- **C primitive calls**: `ccall name arity args...` (e.g., `ccall sys_time 0`, `ccall open_descriptor 1 1`, `ccall output_int 2 stdout 42`)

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

```
zam/
├── src/
│   ├── Lexer.hs              # Lexical analyzer
│   ├── Parser.hs             # Recursive descent parser
│   ├── ZAM.hs                # Lambda IR and compilation
│   ├── Emit.hs               # Bytecode emission
│   └── RuntimeModel/         # Haskell ZAM interpreter
│       ├── Interpreter.hs    # Main execution loop
│       ├── Values.hs         # Tagged pointer representation
│       ├── Stacks.hs         # Stack implementations
│       └── Heap.hs           # Memory management
├── runtime/                  # Caml Light 0.75 runtime (C)
│   ├── interp.c              # Main interpreter
│   ├── trace.c/h             # Tracing infrastructure
│   └── ...
├── test-runtime/             # Testing tools
│   ├── SimpleTests.hs        # Unit tests (cabal test)
│   ├── TraceCompare.hs       # Differential testing
│   ├── TestFile.hs           # Single file test runner
│   └── run-diff-test.sh      # Differential test script
├── data/                     # Example ML programs
│   ├── *.ml                  # Source files
│   └── *.ml.byt              # Compiled bytecode
└── doc/                      # Documentation
    ├── impl.md               # Implementation notes
    └── differential-testing-report.md
```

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
| `test_output_int.ml` | C primitive I/O (output_int) |

Run any example with:
```bash
cabal run zam data/factorial.ml
```

## Testing

The project includes comprehensive testing infrastructure at multiple levels:

### 1. Unit Tests (Haskell Runtime Model)

Tests the Haskell ZAM interpreter with hand-crafted bytecode:

```bash
cabal test runtime-tests
```

**Tests included:**
| Test | Description |
|------|-------------|
| `testConstByte` | Basic constant loading |
| `testConstShort` | 16-bit constant loading |
| `testLetAccess` | Environment binding and access |
| `testAdd` | Integer addition (3 + 5 = 8) |
| `testNestedLet` | Multiple nested bindings |
| `testComparison` | Comparison operators (<) |
| `testEndLet` | Environment cleanup (ENDLET) |
| `testBranchIf` | Conditional branching (BRANCHIF) |
| `testBranchIfNot` | Conditional branching (BRANCHIFNOT) |
| `testLoop` | Simple counter loop (factorial-like) |
| `testPushMark` | Stack marker operations |
| `testGlobals` | Global variable get/set |

### 2. Differential Testing

Compares execution traces between the Haskell model and C runtime to verify they produce identical results:

```bash
# Run differential test on a bytecode file
test-suite/run-diff-test.sh data/factorial.ml.byt

# Or test with simple examples
test-suite/run-diff-test.sh test-suite/fixtures/example1.byt
test-suite/run-diff-test.sh test-suite/fixtures/factorial.byt
```

**How it works:**
1. Runs the bytecode through the Haskell interpreter, captures trace
2. Runs the bytecode through the C runtime with tracing enabled, captures trace
3. Compares traces - they should match exactly (except for pointer values)

**Test files:**
| File | Description |
|------|-------------|
| `test-suite/fixtures/example1.byt` | Simple: `let x = 3 in x + 5` |
| `test-suite/fixtures/example2.byt` | Arithmetic test |
| `test-suite/fixtures/factorial.byt` | Recursive function test |
| `data/factorial.ml.byt` | Full factorial compilation |

### 3. Manual Testing with Haskell Model

Run individual bytecode files through just the Haskell interpreter:

```bash
cabal exec -- runhaskell test-runtime/TestFile.hs data/factorial.ml.byt
```

### 4. Manual Testing with C Runtime

Run bytecode directly with the original Caml Light runtime:

```bash
# Basic run
./runtime/camlrun data/factorial.ml.byt

# With tracing
ZAM_TRACE=/tmp/trace.txt ./runtime/camlrun data/factorial.ml.byt
cat /tmp/trace.txt
```

### 5. Compiler Tests (ML Source Files)

Compile and run ML source files:

```bash
# Compile and run a single file
cabal run zam data/factorial.ml

# The compiler outputs factorial.ml.byt and runs it
```

## Test Data Files

### Bytecode Files (.byt)
These are pre-compiled bytecode files for testing the runtime:

| File | Source | Description |
|------|--------|-------------|
| `test-suite/fixtures/example1.byt` | Hand-written | Simple arithmetic test |
| `test-suite/fixtures/example2.byt` | Hand-written | Branching test |
| `test-suite/fixtures/factorial.byt` | Hand-written | Recursive function |
| `data/*.byt` | Compiled from .ml | Compiler output tests |

### ML Source Files (.ml)
These are ML source files for testing the compiler:

| File | Description | Test Focus |
|------|-------------|------------|
| `data/add.ml` | Two-argument function | Function application |
| `data/arith.ml` | Complex arithmetic | Operator precedence |
| `data/compare.ml` | Comparison operators | <, <=, >, >= |
| `data/factorial.ml` | Recursive factorial | Recursion, conditionals |
| `data/fun.ml` | Anonymous functions | `fun x -> expr` |
| `data/ifelse.ml` | Conditionals | if-then-else |
| `data/power.ml` | Recursive power (2^n) | Recursion |
| `data/time.ml` | C primitive (sys_time) | External calls |
| `data/test_output_int.ml` | C primitive I/O | output_int |

## Technical Details

The compiler follows the ZINC (ZINC Is Not Caml) abstract machine design:
- Arguments passed in a cache (return stack) for efficient tail calls
- Proper handling of recursive bindings using DUMMY/LET/CUR/UPDATE sequence
- Compatible with the original Caml Light runtime bytecode format

### Differential Testing Architecture

The project includes a unique verification approach using a Haskell runtime model to find bugs through differential testing:

#### Why a Haskell Runtime Model?

The original Caml Light 0.75 runtime is vintage code with occasional stability issues (intermittent segfaults with recursive functions). To verify that our compiler generates **correct bytecode** independent of C runtime stability issues, we built:

1. **Haskell Runtime Model** (`src/RuntimeModel/`): A clean-room implementation of the ZAM interpreter in Haskell, following the same semantics as the C runtime but without its memory management issues
2. **C Runtime Instrumentation** (`runtime/trace.c`): Added tracing to capture execution events
3. **Trace Comparison** (`test-runtime/TraceCompare.hs`): Automated comparison of execution traces

This approach allowed us to identify and fix bugs in our understanding of the ZAM semantics by comparing two independent implementations.

#### Differential Testing Procedure

The differential testing works by running the **same bytecode** through both runtimes and comparing execution traces:

```
┌─────────────────┐     ┌─────────────────┐
│  Bytecode File  │────▶│  Haskell Model  │──▶ Trace A
│   (.byt)        │     │  (Interpreter)  │
└─────────────────┘     └─────────────────┘
         │
         │              ┌─────────────────┐
         └─────────────▶│  C Runtime      │──▶ Trace B
                        │  (camlrun)      │
                        └─────────────────┘
                                 │
                                 ▼
                        ┌─────────────────┐
                        │ TraceCompare    │──▶ Match / Mismatch
                        │ (Diff Analysis) │
                        └─────────────────┘
```

**Step-by-Step Process:**

1. **Generate Traces:**
   ```bash
   # Run through Haskell model → produces /tmp/haskell.trace
   cabal exec -- runhaskell test-runtime/TestFile.hs program.byt
   
   # Run through C runtime with tracing → produces /tmp/c.trace
   ZAM_TRACE=/tmp/c.trace ./runtime/camlrun program.byt
   ```

2. **Normalize Traces:**
   - Haskell traces: `TEPush I#5`, `TEApply 5`, `TEReturn 22`
   - C traces: `PUSH I#5`, `APPLY 0x...`, `RETURN 0x...`
   - TraceCompare normalizes both to a common format

3. **Compare Events:**
   - Events are compared pairwise (PUSH vs PUSH, APPLY vs APPLY)
   - Integer values must match exactly
   - Block pointers (B#) are treated as equivalent (addresses differ)
   - Branch decisions (taken/not taken) must match

4. **Analyze Differences:**
   - Mismatches indicate a semantic difference between implementations
   - We debug both sides to understand the correct behavior
   - Usually the C runtime is correct, and we fix the Haskell model

#### Bugs Found via Differential Testing

This approach successfully identified and helped fix several bugs:

| Bug | Description | Fix |
|-----|-------------|-----|
| **Negative Integer Decoding** | `longVal` didn't handle sign extension for negative integers | Convert through `Int64` for proper sign extension |
| **Closure Comparison** | BRANCHIFGT compared `n > closure_ptr` instead of `n > 0` | Treat block pointers as 0 in comparisons |
| **Recursive Closure Environment** | Heap-stored closure env wasn't updated after UPDATE | Added `heapStoreClosureEnv` to update heap blocks |
| **PC Advancement in CUR** | Wrong PC position when calculating closure target | Read offset before getting current PC |
| **Branch Offset Calculation** | Off-by-2 error in branch target calculation | Corrected offset math relative to end of instruction |

#### Test Results

Current status: **All tests pass with 100% trace match**

| Test | Description | Status |
|------|-------------|--------|
| `test-suite/fixtures/example1.byt` | Simple arithmetic: `3 + 5 = 8` | ✅ PASS |
| `test-suite/fixtures/factorial.byt` | Recursive factorial (step-3) | ✅ PASS |
| `data/factorial.ml.byt` | Full compiled factorial | ✅ PASS |

**Trace Match Rate:** 100% for matching events (pointer values differ but are normalized)
