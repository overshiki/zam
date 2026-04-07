# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- **Haskell runtime CONSTBYTE/CONSTSHORT semantics** — Changed from re-encoding (`valLong`) to raw load (`Value`), aligning Haskell with Caml Light semantics. This fixes wrong results on all compiled `.byt` files (e.g., factorial went from I#2640 to correct I#120).
- **Haskell runtime CUR offset calculation** — Fixed off-by-2 error in closure code address computation (`pc + offset` → `pc + offset - 2`). This fixes function application results (e.g., `fun.ml` went from I#1045 to correct I#11).
- **Haskell hand-crafted test constants** — Rewrote `SimpleTests.hs` and `TestBranch.hs` to use Caml Light tagged integer encoding (`camlInt` helper with `n * 2 + 1`). Fixed `shortBytes` bug (`shiftL` → `shiftR`).
- **Rust runtime `LET` environment binding order** — Fixed `env.push(accu)` (appends) to `env.insert(0, accu)` (prepends) in `zam-runtime-rust/src/interp.rs`. This fixes `ACCn` instruction indexing, resolving wrong results on `arith.ml` (23→16), `ifelse.ml` (0→42), and `compare.ml` (1→0). Differential test now 10/10 match.

### Changed

- **Differential testing report updated** — All 10 test files now produce correct results in Haskell. Identified 3 deterministic bugs in Rust runtime (`arith.ml`, `ifelse.ml`, `compare.ml`), later confirmed as a single `LET` environment-binding-order bug and fixed.

## [0.1.0.0] — 2026-04-05

### Added

- **Stochastic test system** (`test-runtime/test-stochastic.sh`) — Runs tests N times and reports statistical metrics (success rate, mean time, exit code distribution). Supports both Haskell and C runtimes with side-by-side comparison.
- **C_CALL primitive support in Haskell model** — Implemented C_CALL1..C_CALLN opcodes (18-23) with primitive table including `output_int` simulation.
- **Differential testing framework** — `DifferentialTest.hs` compares execution traces between Haskell and C runtimes.
- **Trace comparison tool** (`TraceCompare.hs`) — Normalizes and compares trace files from different runtimes.

### Fixed

- **C runtime build system** — Created self-contained runtime build in `runtime/` directory with local config files (`m.h`, `s.h`, `version.h`), build tools, and fixed Makefile sed escaping for `prims.c` generation.
- **C runtime SIGSEGV on recursion** — Previously ~40-60% crash rate on recursive programs (`factorial.ml`, `power.ml`). Current build no longer crashes but fails silently on some recursive/C-call programs.
- **Negative integer decoding** — `longVal` now uses `Int64` for proper sign extension of negative integers.
- **Closure comparison in BRANCHIFGT** — Block pointers no longer treated as large integers in comparisons.
- **Recursive closure environment** — Heap environment updated after UPDATE instruction.
- **PC advancement in CUR** — Read offset before getting PC to compute correct closure address.
- **Return address in APPLY** — Use already-advanced PC for return frame.
- **Branch offset calculations** — Off-by-2 fixed in branch targets (`pc + offset - 2`).
- **RETURN stack cleanup** — MARK value now explicitly popped from argument stack.

### Infrastructure

- **Haskell runtime model** (`RuntimeModel`) — Full ZAM/Caml Light interpreter with:
  - Value representation (`Value` newtype with tagged integers and block pointers)
  - Heap management with GC colors and block headers
  - Argument and return stacks
  - Complete opcode dispatch table (0-98)
  - Trace event system for debugging
- **Emitter module** (`Emit.hs`) — Full ZAM instruction serialization with label backpatching, relocation handling, and executable file writer with proper trailer format.
- **Compiler frontend** (`ZAM.hs`, `Lexer.x`, `Parser.y`) — ML subset compiler targeting ZAM bytecode.

## Historical

### 2026-03-31 — Initial Setup

- Created self-contained C runtime build system in `runtime/`
- Compiled `camlrun` executable successfully
- Set up Haskell build configuration with cabal
- Implemented `Emit.hs` with full instruction serialization
- Fixed type errors and monadic composition in `ZAM.hs`

### Background

This project is a compiler and runtime for a subset of ML targeting the ZINC Abstract Machine (ZAM), based on the Caml Light 0.75 implementation. It includes:

- **Compiler** (`zam` executable) — Compiles `.ml` files to `.byt` bytecode
- **Haskell Model** (`RuntimeModel`) — Reference interpreter for verification and differential testing
- **C Runtime** (`runtime/camlrun`) — Original Caml Light interpreter (vintage, has stability issues)
- **Rust Runtime** (`rzamrun`) — New implementation with memory safety and performance focus
