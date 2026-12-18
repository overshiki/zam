# ZAM — ZINC Abstract Machine Compiler and Runtime

A compiler for a subset of ML (Caml Light) targeting the ZINC Abstract Machine
(ZAM), together with a Haskell runtime that executes the bytecode it produces.
The Haskell runtime is the only runtime: `zam` compiles a source file and runs
it in-process.

Background on the machine: [docs/zinc.md](docs/zinc.md).

## Quick Start

Requires GHC 9.6.x or 9.8.x (the `base` bound accepts 4.18 and 4.19).

```bash
cabal build all
cabal run zam -- data/factorial.ml
cabal test all
```

`data/factorial.ml` prints:

```
Compiling data/factorial.ml...
Running data/factorial.ml.byt with Haskell runtime...
Result: I#120
data/factorial.ml.byt finished.
```

The compiler writes `<source>.ml.byt` next to the source file before running
it. See [docs/usage.md](docs/usage.md) for more.

## Layout

| Path | Contents |
|------|----------|
| `zam-compiler/` | Lexer, parser, lambda IR (`src/`), bytecode emitter, the `zam` CLI (`app/Main.hs`) and golden tests (`test/GoldenTests.hs`) |
| `zam-runtime/` | Haskell ZAM runtime library — modules `RuntimeModel.*` — and unit tests (`test/SimpleTests.hs`) |
| `data/` | Example ML programs |
| `test-suite/` | Standalone runtime drivers, not wired into cabal |
| `tools/` | Developer utilities (`trace_bytecode.hs`) |
| `docs/` | Usage guide, runtime notes, ZINC overview |

## Bytecode Format

A `.byt` file is `code ++ global data ++ 12-byte trailer`, where the trailer is
big-endian `(code_size, data_size, magic 0x5a414d31 "ZAM1")`. The layout is
defined once in `RuntimeModel.Bytecode` and read back by
`RuntimeModel.runBytecodeFile`.

## Supported Language Features

- Literals: integers and floats
- Arithmetic: integer `+`, `-`, `*`; float `+.`, `-.`, `*.`, `/.`
- Comparisons: `<`, `<=`, `>`, `>=`, `=` (integers)
- `let`, `let rec` and `and` bindings (including function bindings), `if ... then ... else`, `fun x y -> ...`
- Function application `f a b` (compiled to one `PUSHMARK`, one `APPLY`)
- Primitive calls: `ccall name arity args...` (floats, arrays, `sys_time`, `output_int`, ...)

## Tests

`cabal test all` runs two suites:

- **`runtime-tests`** (`zam-runtime/test/SimpleTests.hs`) — hand-crafted
  bytecode unit tests for the interpreter: constants, environment access,
  arithmetic, comparisons and branches, loops, stack markers, globals, and
  the garbage collector (nursery overflow with promoted roots, a major cycle
  that bounds the old generation, the write barrier for a young value stored
  into an old block, boxed floats).
- **`golden-tests`** (`zam-compiler/test/GoldenTests.hs`) — compiles each
  `data/*.ml` source in-process and runs the assembled bytecode, asserting the
  final value:

| Source | Expected |
|--------|----------|
| `data/factorial.ml` | `I#120` |
| `data/ifelse.ml` | `I#42` |
| `data/arith.ml` | `I#16` |
| `data/fun.ml` | `I#11` |
| `data/power.ml` | `I#1024` |
| `data/gaussian.ml` | `I#699` |
| `data/add.ml` | `I#7` |

## Status

Prototype. All `data/*.ml` programs run to completion; the golden tests pin
the integer and Gaussian examples above.

The heap follows Caml Light's memory model: a bump-allocated nursery emptied
by promotion into an old generation of 4 KiB pages with a coalescing free
list, a minor collector, a write barrier, and a single incremental tricolour
mark-and-sweep cycle. Floats are boxed `Double_tag` blocks.

Partial application (`GRAB` hitting `MARK`) is not implemented yet, and some
array examples remain unverified.

## License

MIT License — see [LICENSE](LICENSE).
