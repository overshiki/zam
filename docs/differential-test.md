# Differential Testing: Validating the Haskell and Rust Runtimes

This document explains how we verify that our Haskell and Rust ZAM runtimes produce the same results as the reference Caml Light C runtime.

## What is Differential Testing?

Differential testing means running the **same program** through multiple implementations and checking that they all produce the **same output**. If they disagree, at least one has a bug.

We have three ZAM runtime implementations:

| Runtime | Language | Purpose |
|---------|----------|---------|
| **C** (`runtime/camlrun`) | C | The original Caml Light 0.75 reference implementation |
| **Haskell** (`RuntimeModel`) | Haskell | Our reference model — designed to be obviously correct |
| **Rust** (`rzamrun`) | Rust | Our production runtime — fast and memory-safe |

> **The goal:** Haskell and Rust must agree with C on every test. When C crashes or fails silently, Haskell and Rust should still agree with each other.

---

## How It Works

### Test Files

We use `.byt` files — Caml Light bytecode — as the common input format. All three runtimes read and execute the same bytecode file.

```
┌─────────────┐     ┌─────────────┐     ┌─────────────┐
│  C Runtime  │     │  Haskell    │     │    Rust     │
│  (camlrun)  │     │  (Runtime)  │     │    (rzamrun)   │
└──────┬──────┘     └──────┬──────┘     └──────┬──────┘
       │                   │                   │
       └───────────────────┼───────────────────┘
                           │
                    ┌───────┴───────┐
                    │  .byt file    │
                    │  (bytecode)   │
                    └───────────────┘
```

### Running a Single Test

```bash
# Run a single file through all three runtimes
cd /home/le/lang/haskell/zam

# Haskell
cabal exec -- runhaskell -izam-runtime-model/src tools/trace_bytecode.hs test-suite/fixtures/factorial.byt
# → Final result: I#120

# Rust
./rzamrun/target/release/rzamrun test-suite/fixtures/factorial.byt
# → Result: I#120

# C
./runtime/camlrun test-suite/fixtures/factorial.byt
# → (silent exit 0)
```

### Running the Full Test Suite

```bash
# Run all 10 test files × 15 runs × 3 runtimes = 450 total executions
python3 /tmp/run_differential_tests.py
```

This produces a summary report like:

```
Haskell: 150/150 (100%)
C:       112/150 (74%)
Rust:    150/150 (100%)
Haskell≈Rust matches: 7/10 files
```

---

## The Test Suite

Our test suite covers progressively complex language features:

| # | File | What It Tests | Expected Result |
|---|------|---------------|-----------------|
| 1 | `test-suite/fixtures/example1.byt` | Constants, LET, ADDINT | `1 + 2 = 3` |
| 2 | `test-suite/fixtures/example2.byt` | Constant loading | `1` |
| 3 | `test-suite/fixtures/factorial.byt` | Recursion (hand-crafted) | `5! = 120` |
| 4 | `data/factorial.ml.byt` | Recursion (compiled ML) | `5! = 120` |
| 5 | `data/test_simple_calle.ml.byt` | C primitive calls | `output_int 42` → unit |
| 6 | `data/power.ml.byt` | Recursion, MULINT | `2^10 = 1024` |
| 7 | `data/arith.ml.byt` | Mixed arithmetic | `10 + 3×2 = 16` |
| 8 | `data/ifelse.ml.byt` | Conditional branching | `5 < 10 → 42` |
| 9 | `data/compare.ml.byt` | Comparison operators | `5 ≥ 10 → 0` |
| 10 | `data/fun.ml.byt` | Function application | `f(10)` where `f(x)=x+1 → 11` |

### Where the `.byt` Files Come From

Some are **hand-crafted** (written byte-by-byte to test specific opcodes). Others are **compiled from ML source** using our `zam` compiler:

```ocaml
(* data/arith.ml *)
let x = 10 in
let y = 3 in
x + y * 2
```

```bash
# Compile ML to bytecode
cabal exec zam -- data/arith.ml
# Produces: data/arith.ml.byt
```

---

## Results Summary

### Current State (After Fixes)

After fixing two semantic bugs in the Haskell model, here is where we stand:

| File | Haskell | C | Rust | Status |
|------|---------|---|------|--------|
| `test-suite/fixtures/example1.byt` | ✅ I#3 | (silent) | ✅ I#3 | **Match** |
| `test-suite/fixtures/example2.byt` | ✅ I#1 | (silent) | ✅ I#1 | **Match** |
| `test-suite/fixtures/factorial.byt` | ✅ I#120 | ⚠️ fails | ✅ I#120 | **Match** |
| `factorial.ml.byt` | ✅ I#120 | ⚠️ fails | ✅ I#120 | **Match** |
| `test_simple_calle.ml.byt` | ✅ I#0 | ❌ fails | ✅ I#0 | **Match** |
| `power.ml.byt` | ✅ I#1024 | ⚠️ fails | ✅ I#1024 | **Match** |
| `arith.ml.byt` | ✅ I#16 | (silent) | ❌ I#23 | **Rust bug** |
| `ifelse.ml.byt` | ✅ I#42 | (silent) | ❌ I#0 | **Rust bug** |
| `compare.ml.byt` | ✅ I#0 | (silent) | ❌ I#1 | **Rust bug** |
| `fun.ml.byt` | ✅ I#11 | (silent) | ✅ I#11 | **Match** |

**Score: 7/10 files match between Haskell and Rust.**

### What the Results Mean

- ✅ **Haskell = Rust = expected**: These files work correctly in both our runtimes. The C runtime either agrees (silent success) or fails (known instability).
- ❌ **Haskell ≠ Rust**: Three files (`arith`, `ifelse`, `compare`) show different results. Since Haskell produces the mathematically correct answer (verified against the ML source), these are **bugs in the Rust runtime**.

---

## The Two Fixes That Made Haskell Correct

Earlier, Haskell produced wrong results on most files. Two bugs were found and fixed:

### Fix 1: CONSTBYTE Loaded the Wrong Value

**The bug:** When Haskell saw `CONSTBYTE 7`, it re-encoded it as `Value((7 << 1) | 1)` — but the bytecode already contains pre-encoded values.

```
Caml Light encoding: integer 3 → bytecode byte 7 (because 7 = (3 << 1) | 1)

Before fix: CONSTBYTE 7 → valLong(7) = Value(15) → longVal = 7  (WRONG: read 7 as integer 7)
After fix:  CONSTBYTE 7 → Value(7)  → longVal = 3  (RIGHT: 7 is the encoding of integer 3)
```

This caused `test-suite/fixtures/factorial.byt` to compute `11 × 8 × 5 × 2 × 3 = 2640` instead of `5 × 4 × 3 × 2 × 1 = 120`.

**Code change in `src/RuntimeModel/Interpreter.hs`:**
```haskell
-- BEFORE (wrong — re-encodes)
let val = valLong (fromIntegral b)

-- AFTER (correct — raw load)
let val = Value (fromIntegral b)
```

### Fix 2: CUR Created Clauses Pointing to the Wrong Address

**The bug:** The `CUR` instruction (creates a closure) computed the target code address without accounting for the 2-byte offset field it had already read.

```
Byte position:  10    11-12    13
Instruction:    CUR   offset   LET
                04    F9 FF    40

Before fix: target = pc + offset = 13 + (-7) = 6   (jumps into middle of closure body)
After fix:  target = pc + offset - 2 = 13 + (-7) - 2 = 3  (jumps to start of closure body)
```

This caused function applications to execute the wrong instructions. `fun.ml` (which defines `f x = x + 1` and calls `f 10`) returned `1034` instead of `11`.

**Code change in `src/RuntimeModel/Interpreter.hs`:**
```haskell
-- BEFORE (wrong)
let targetAddr = fromIntegral pc + fromIntegral offset

-- AFTER (correct)
let targetAddr = fromIntegral pc + fromIntegral offset - 2
```

---

## Known Issues

### C Runtime

The C runtime (`runtime/camlrun`) is the original Caml Light 0.75 interpreter. It has known stability issues:

| Issue | Affected Files | Symptom |
|-------|----------------|---------|
| Recursion bugs | `test-suite/fixtures/factorial.byt`, `factorial.ml.byt`, `power.ml.byt` | Fails silently ~30-50% of runs |
| C primitive calls | `test_simple_calle.ml.byt` | Always fails |
| Simple programs | `test-suite/fixtures/example1.byt`, `arith.ml.byt`, etc. | Works fine |

These are **not our bugs** — they are inherited from the vintage Caml Light codebase. We use the C runtime as a reference only when it succeeds.

### Rust Runtime Bugs

Three test files reveal bugs in the Rust runtime:

| File | Expected | Rust Output | Likely Cause |
|------|----------|-------------|--------------|
| `arith.ml.byt` | `16` (10 + 3×2) | `23` | MULINT/ADDINT precedence or operand order |
| `ifelse.ml.byt` | `42` (5 < 10 → 42) | `0` | BRANCHIF condition inverted |
| `compare.ml.byt` | `0` (5 ≥ 10 → 0) | `1` | GEINT condition inverted |

These are **deterministic** — Rust produces the same wrong result on every run, making them straightforward to debug.

---

## How to Run Differential Tests Yourself

### Quick Check (Single File)

```bash
cd /home/le/lang/haskell/zam

# Pick any .byt file
FILE=data/arith.ml.byt

# Run all three runtimes
echo "=== Haskell ===" && cabal exec -- runhaskell -izam-runtime-model/src tools/trace_bytecode.hs $FILE | grep "Final result"
echo "=== Rust ==="    && ./rzamrun/target/release/rzamrun $FILE | grep "Result"
echo "=== C ==="       && ./runtime/camlrun $FILE && echo "C exit: $?"
```

### Full Test Suite

```bash
# Run the automated test suite (10 files × 15 runs × 3 runtimes)
python3 /tmp/run_differential_tests.py
```

### Unit Tests (Haskell Only)

```bash
# Fast unit tests for the Haskell model
cabal test runtime-tests
```

---

## Interpreting the Results

### Green (Match)

```
Haskell: I#120
Rust:    I#120
```

✅ Both runtimes agree. This is the expected outcome for a correct implementation.

### Red (Mismatch)

```
Haskell: I#16   ← mathematically correct (10 + 3×2 = 16)
Rust:    I#23   ← wrong result
```

❌ The runtimes disagree. Check the ML source to determine which is correct. The one matching the source has the bug.

### Gray (C Runtime Fails)

```
C: (no output, exit code ≠ 0)
```

⚠️ The C runtime failed. This is a known issue — compare Haskell and Rust instead.

---

## Architecture

The differential test runner (`/tmp/run_differential_tests.py`) works like this:

```python
def run_haskell(filepath):
    result = subprocess.run(
            ["cabal", "exec", "--", "runhaskell", "-izam-runtime-model/src",
             "tools/trace_bytecode.hs", filepath], ...)
    return extract_result(result.stdout)

def run_rust(filepath):
    result = subprocess.run(["./rzamrun/target/release/rzamrun", filepath], ...)
    return extract_result(result.stdout)

def run_c(filepath):
    result = subprocess.run(["./runtime/camlrun", filepath], ...)
    return check_exit_code(result)

# Run each file 15 times, collect statistics
for file in test_files:
    h = stochastic_run(run_haskell, file, 15)
    r = stochastic_run(run_rust, file, 15)
    c = stochastic_run(run_c, file, 15)
    report(file, h, r, c)
```

---

## See Also

- `devlog/differential-testing-report.md` — Full technical report with per-file analysis
- `devlog/performance.md` — Performance benchmarks comparing all three runtimes
- `devlog/rust-runtime-impl.md` — Implementation notes for the Rust runtime
- `test-runtime/SimpleTests.hs` — Haskell unit tests (13 tests covering core opcodes)
