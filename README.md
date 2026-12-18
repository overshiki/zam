# ZAM — ZINC Abstract Machine Compiler and Runtime

A compiler for a subset of ML (Caml Light) targeting the ZINC Abstract Machine
(ZAM), together with a Haskell runtime that executes the bytecode it produces.
The Haskell runtime is the only runtime: `zam` compiles a source file and runs
it in-process through `RuntimeModel`.

Background on the machine: [docs/zinc.md](docs/zinc.md).

## Quick Start

Requires GHC 9.6.x or 9.8.x (the `base` bound accepts 4.18 and 4.19).

```bash
cabal build all
cabal run zam -- data/factorial.ml
cabal test all
```

`cabal run zam -- data/factorial.ml` prints:

```
Compiling data/factorial.ml...
Running data/factorial.ml.byt with Haskell runtime...
Result: I#120
data/factorial.ml.byt finished.
```

The compiler writes `<source>.ml.byt` next to the source file before running
it; remove them with `rm -f data/*.byt`. See [docs/usage.md](docs/usage.md)
for more.

## Layout

| Path | Contents |
|------|----------|
| `zam-compiler/` | Lexer, parser, lambda IR (`src/`), bytecode emitter, the `zam` CLI (`app/Main.hs`) and golden tests (`test/GoldenTests.hs`) |
| `zam-runtime/` | Haskell runtime library — modules `RuntimeModel.*` — and its unit tests (`test/SimpleTests.hs`) |
| `data/` | Example ML programs |
| `tools/` | Developer utilities (`trace_bytecode.hs`) |
| `docs/` | Usage guide, runtime notes (historical), ZINC overview |

Two leftovers are not built: `test-suite/` holds legacy standalone drivers from
before the cabal test suites, and `tools/create-deep-recursion-byt.py` is an
old helper.

## Runtime

`zam-runtime` exposes these modules:

| Module | Role |
|--------|------|
| `RuntimeModel` | Re-exports, top-level `runBytecodeFile` entry points |
| `RuntimeModel.Values` | `Value` newtype (tagged integers, block pointers), headers, tags |
| `RuntimeModel.Stacks` | Argument and return stacks |
| `RuntimeModel.Heap` | Two-generation heap and both garbage collectors |
| `RuntimeModel.Bytecode` | Single definition of the `.byt` container and loader |
| `RuntimeModel.Interpreter` | ZAM state, instruction dispatch, roots, primitives |

Memory follows Caml Light's design:

- A bump-allocated **nursery** of 32 768 words (minimum 4 096, maximum
  32 768). Blocks larger than 256 words go straight to the old generation.
- **Minor collection**: promote live young blocks by copying them into the
  old generation (`oldify`), leave a forwarding value behind, reset the
  nursery, and re-promote from the remembered set (a ref table of field
  addresses, written by the `Modify` barrier).
- **Old generation**: 4 KiB pages tracked by a page table (`InYoung` /
  `InHeap`) plus a coalescing free list; chunks are added when the free list
  cannot satisfy a request; no compaction.
- **Major collection**: a single endless incremental tricolour mark-and-sweep
  cycle (gray worklist, heap rescan fallback, white-to-free-list sweep),
  paced by `percent_free` and words allocated, polled from the interpreter's
  step loop.
- **Roots** come from the interpreter state: accumulator, argument stack
  (skipping `MARK`), return frames (environment and cache), current
  environment and globals.
- **Floats** are boxed `Double_tag` blocks holding the IEEE-754 bits, so the
  collector scans or moves them like any other block.

## Bytecode Format

A `.byt` file is `code ++ global data ++ 12-byte trailer`, where the trailer is
big-endian `(code_size, data_size, magic 0x5a414d31 "ZAM1")`. The layout is
defined once in `RuntimeModel.Bytecode` and read back by
`RuntimeModel.runBytecodeFile`.

## Supported Language Features

- Literals: integers and floats
- Arithmetic: integer `+`, `-`, `*`; float `+.`, `-.`, `*.`, `/.`
- Comparisons: `<`, `<=`, `>`, `>=`, `=` (integers)
- `let`, `let rec` and `and` bindings (including function bindings),
  `if ... then ... else`, `fun x y -> ...`
- Function application `f a b` (compiled to one `PUSHMARK`, one `APPLY`)
- Primitive calls `ccall name arity args...`:
  - math: `exp`, `log`, `sqrt`, `pow`, `sin`, `cos`, `tan`, `log10`,
    `abs_float`, `int_of_float` (truncates), `float_of_int` — implemented in
    the runtime's primitive table
  - arrays: `make_array`, `array_get`, `array_set`, `array_length`
  - I/O: `output_int` (traced, returns unit)

  The emitter also knows names such as `output_char`, `flush`, `sys_time`,
  `open_descriptor`, `sys_open` and `close_out`, but the runtime has no entry
  for them and returns `0` with an "Unknown C primitive" trace event.

Partial application (`GRAB` hitting `MARK`) is not implemented yet.

## Tests

`cabal test all` runs two suites:

- **`runtime-tests`** (`zam-runtime/test/SimpleTests.hs`, 20 cases) —
  hand-crafted bytecode unit tests for the interpreter: constants, environment
  access, arithmetic, comparisons and branches, loops, stack markers, globals,
  primitives, and the collector:
  nursery overflow with promoted roots, a major cycle that bounds the old
  generation, a write barrier keeping a young value alive across a minor
  collection, and a boxed-float round-trip (`1.1`, `1.3`).
- **`golden-tests`** (`zam-compiler/test/GoldenTests.hs`, 7 cases) — compiles
  each `data/*.ml` source in-process and runs the assembled bytecode, asserting
  the final value:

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

Prototype. All `data/*.ml` programs run to completion, and the suites above are
the correctness net.

Known gaps:

- Partial application is unimplemented (see above).
- Some array examples are unverified (`data/array_get_simple.ml` currently
  prints `I#0`), and `data/gaussian_kernel_simple4.ml` yields `I#3`.
- The mark-slice heap-rescan fallback and the Blue-merge-into-free-list sweep
  branch are only exercised indirectly.

## License

MIT License — see [LICENSE](LICENSE).
