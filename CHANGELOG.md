# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **Garbage collector following Caml Light's memory model** —
  `RuntimeModel.Heap` now has a bump-allocated nursery (32 768 words) emptied
  by promotion-copy into an old generation of 4 KiB pages with a coalescing
  free list, a populated page table, `oldify`/`minorCollection`, a single
  endless incremental tricolour mark-and-sweep cycle (`startCycle`,
  `markSlice`, `sweepSlice`, `majorCollectionSlice`, paced by `percent_free`
  and words allocated), and the `Modify`/`initialize` write barriers behind a
  ref table. The interpreter enumerates the ZAM roots (`zamAccu`, `zamAsp`,
  `zamRsp` frames, `zamEnv`, `zamGlobals`) and routes its stores through the
  barriers.
- **Floats are boxed `Double_tag` blocks** holding the IEEE-754 bits
  (`doubleToBits`/`bitsToDouble`, `heapAllocDouble`/`heapGetDouble`,
  `allocFloat`/`readDouble`); `encodeFloatVal`/`decodeFloatVal` with
  `unsafeCoerce` are gone. `int_of_float` now truncates like Caml Light
  instead of rounding, fixing the wrong float results in `data/float_*.ml`
  and `data/math_test.ml`.
- **`RuntimeModel.Bytecode`** — single definition of the `.byt` container
  (`code ++ global data ++ trailer`), global value encoding/decoding and the
  `loadBytecode`/`runBytecodeFile` entry points used by `zam` and the golden
  tests.
- **Golden test suite** (`zam-compiler/test/GoldenTests.hs`, cabal test suite
  `golden-tests`) — compiles each `data/*.ml` example with the compiler library
  and runs the assembled `.byt` bytes in-process with `RuntimeModel`, asserting
  the final value (factorial, ifelse, arith, fun, power, gaussian, add).
- **`zam-compiler` library stanza** — exposes `ZAM`, `Emit`, `Lexer` and
  `Parser` so the tests drive the compiler in-process; the CLI entry point
  moved to `app/Main.hs`.

### Changed

- **Package `zam-runtime-model` renamed to `zam-runtime`** — directory, cabal
  file and package name; the library modules keep the `RuntimeModel.*` names.
- **Bytecode trailer replaced**: the 20-byte Caml Light `CL07` trailer is gone;
  the file now ends with a 12-byte big-endian trailer (code_size, data_size,
  magic `0x5a414d31` "ZAM1"). Nothing external remains that reads CL07.
- **Global/literal data is actually serialized**: `Emit.hs` no longer writes a
  hardcoded single-field global block; it emits one initial value per global
  slot (slot 0 reserved for unit), so `GETGLOBAL`/`SETGLOBAL` and non-inline
  literals work end to end.
- **`base` bound widened** (`^>=4.18.3.0 || ^>=4.19.2.0`) in both packages, so
  plain `cabal build` / `cabal test` work with GHC 9.6.x and 9.8.x; docs no
  longer require `--with-compiler=ghc-9.6.7 --offline`.

### Removed

- **C runtime** (`zam-runtime-c/`) — original Caml Light 0.75 interpreter; the
  Haskell runtime is now the only runtime.
- **Rust runtime** (`zam-runtime-rust/`, `Cargo.toml`, `Cargo.lock`) — removed
  with the workspace root.
- **Agda model and extracted runtime** (`agda/`, `RuntimeModel.Verified`,
  `RuntimeModel.Common.*`) — removed, along with the `--agda` flag.
- **Runtime selection flags** (`--runtime c|rust|haskell`) — `zam` now always
  runs bytecode in-process with the Haskell runtime model.
- **Differential-test harness** (`test-suite/DiffTest.hs`,
  `DifferentialTest.hs`, `TraceCompare.hs`, `run-diff-test.sh`,
  `run-differential-test.sh`, `benchmark.sh`, `perf-measure.sh`,
  `test-stochastic.sh`) — all depended on the C runtime.
- **`zamClosures` side table** — heap closures are the only closure
  representation; the untracked `[(CodeAddr, [Value])]` registry in `ZAMState`
  could not be updated by a moving collector and is gone.
- **Runtime-specific docs** — `docs/runtime.md`, `docs/runtime-rust.md`,
  `docs/runtime-haskell-agda.md`, `docs/differential-test.md`,
  `docs/two-runtimes-implementation.md`, `docs/using-verified-runtime.md`.

### Changed

- **`zam-compiler` no longer depends on `process`** — bytecode is executed
  in-process instead of via `callProcess`.

### Fixed

- **Multi-argument function application** — `Parser.parseApp` folded `f a b`
  into nested single-argument applications, so each argument got its own
  `PUSHMARK … APPLY` and the callee's second `GRAB` met the inner `MARK`,
  crashing with `Env index … out of bounds` (e.g. `data/add.ml`). Applications
  now compile to one `PUSHMARK` with the arguments pushed right-to-left and a
  single `APPLY`; `data/add.ml` yields `I#7` and every `data/*.ml` runs to
  completion.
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
- **Haskell Runtime Model** (`RuntimeModel`) — The single interpreter, run in-process by `zam`

Entries above referring to the C runtime, the Rust runtime and the Agda
extraction describe work that has since been removed.
