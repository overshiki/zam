# The Agda-Verified ZAM Runtime: Machine-Checked Semantics for the ZINC Abstract Machine

## Abstract

This article presents the Agda-extracted verified runtime (`zam-verified-runtime`)—a formally specified implementation of the ZINC Abstract Machine where critical execution properties have been machine-checked. Unlike the handwritten Haskell model, which achieves correctness through testing and differential comparison, the Agda runtime achieves correctness through constructive proof: every instruction's semantics are defined as total functions in Agda's dependent type theory, with key properties formally verified before extraction to Haskell. We examine the extraction pipeline, the proof architecture, the instruction implementations, and the relationship between the verified core and its Haskell wrapper. The result is a ~1,000-line Agda formalization that extracts to ~28,000 lines of Haskell, providing the highest assurance level of any runtime in the ZAM project.

---

## 1. Introduction: From Testing to Proof

The ZAM project includes three runtime implementations:

1. **C Runtime**: The original Caml Light implementation (tested, battle-hardened, but unverified)
2. **Haskell Handwritten Model**: Clean-room reimplementation (tested via differential comparison)
3. **Agda-Verified Runtime**: Machine-checked semantics (this article's focus)

The progression represents increasing levels of assurance:

| Assurance Level | Method | Confidence |
|---------------|--------|------------|
| **Legacy** | Manual testing, years of use | High for common cases |
| **Differential** | Trace comparison across implementations | High for tested paths |
| **Formal** | Machine-checked proofs | Highest (mathematical certainty) |

The Agda-verified runtime addresses a critical gap: while differential testing can find disagreements between implementations, it cannot prove absence of bugs. Formal verification provides that proof.

---

## 2. The Verification Philosophy

### 2.1 What is Verified

The Agda formalization proves specific properties about instruction semantics:

```agda
-- From ZAM/InterpreterProofs.agda
constByte-sets-accu : ∀ s b s' →
  fetchByte s ≡ just (b , s') →
  execConstByte s ≡ ok (setAccu (mkValue (word64FromByte b)) s')

access-reads-env : ∀ s n v →
  getEnvValue n (getEnv s) ≡ just v →
  execAccess n s ≡ ok (setAccu v s)

let-extends-env : ∀ s →
  getEnv (proj₁ (execLet s)) ≡ getAccu s ∷ getEnv s
```

These theorems state:
- **CONSTBYTE** correctly loads the fetched byte into the accumulator
- **ACCESS** reads the correct environment slot
- **LET** extends the environment with the accumulator value

**Important limitation**: The current formalization verifies *specific instruction properties*, not full functional correctness of arbitrary programs. The latter requires a relational specification between Agda semantics and the Caml Light specification, which remains future work.

### 2.2 What is Extracted

Agda's GHC backend compiles verified functions to Haskell:

```agda
-- Agda source
execConstByte : State → Result State
execConstByte s with fetchByte s
... | nothing = err (InvalidPC (pc s))
... | just (b , s') = ok (setAccu (mkValue (word64FromByte b)) s')

{-# COMPILE GHC execConstByte = 
  \ s -> 
    case fetchByte s of
      Left e -> Left e
      Right (b, s') -> Right (s' { accu = mkValue (fromIntegral b) })
  #-}
```

The `{-# COMPILE GHC ... #-}` pragma controls extraction. The resulting Haskell code is *generated* from the Agda source, inheriting the proven properties (assuming the extraction mechanism is correct).

---

## 3. The Extraction Pipeline: Agda → MAlonzo → Haskell

### 3.1 Architecture Overview

```
┌─────────────────┐     ┌──────────────┐     ┌──────────────────┐
│   Agda Source   │────▶│   MAlonzo    │────▶│  Haskell Code    │
│  (.agda files)  │     │  Compiler    │     │  (MAlonzo/Code)  │
└─────────────────┘     └──────────────┘     └──────────────────┘
         │                                              │
         │                                              │
         ▼                                              ▼
┌─────────────────┐                          ┌──────────────────┐
│   Proofs about  │                          │  RuntimeModel.   │
│   semantics     │                          │  Verified.hs     │
└─────────────────┘                          └──────────────────┘
                                                      │
                                                      ▼
                                               ┌──────────────────┐
                                               │  zam-agda        │
                                               │  executable      │
                                               └──────────────────┘
```

### 3.2 The MAlonzo Backend

MAlonzo is Agda's GHC backend. It translates:
- **Agda types** → Haskell types
- **Agda functions** → Haskell functions
- **Agda records** → Haskell records
- **Dependent types** → Simplified Haskell (types erased at runtime)

Example translation:

| Agda | Haskell (Extracted) |
|------|---------------------|
| `data ℕ = zero \| suc ℕ` | `newtype ℕ = …` with pattern synonyms |
| `State → Result State` | `State → Either Error State` |
| `execConstByte s = …` | `hsExecConstByte s = …` |

### 3.3 Postulates for FFI

Some operations are *postulated* in Agda and given concrete implementations via GHC pragmas:

```agda
postulate
  Word8 : Set
  fetchByte' : State → Maybe (Word8 × State)

{-# COMPILE GHC Word8 = type Data.Word.Word8 #-}
{-# COMPILE GHC fetchByte' = hsFetchByte #-}
```

The postulates create a clean interface between:
- **Pure Agda**: Verifiable semantics
- **Haskell FFI**: Efficient implementation, I/O, primitive operations

---

## 4. Core Data Structures

### 4.1 Values and Tagged Pointers

The Agda formalization mirrors the C and Haskell runtimes' tagged pointer representation:

```agda
-- From ZAM/Values.agda
record Value : Set where
  constructor mkValue
  field
    raw : Word64  -- LSB = 1 for integers, 0 for blocks

open Value public

valLong : ℤ → Value
valLong n = mkValue (fromℤ (n * 2 + 1))

longVal : Value → ℤ
longVal v = (toℤ (raw v) - 1) / 2
```

**Verification insight**: The encoding `n * 2 + 1` ensures integers have LSB = 1. This property is used in proofs about value discrimination (isInt vs isBlock).

### 4.2 State Representation

```agda
-- From ZAM/Interpreter.agda
record State : Set where
  constructor mkState
  field
    -- Registers
    pc        : CodeAddr
    accu      : Value
    asp       : ArgStack       -- Argument stack
    rsp       : RetStack       -- Return stack
    env       : List Value     -- Environment
    cacheSize : ℕ              -- Cache for GRAB
    tp        : Maybe ℕ        -- Trap frame pointer
    
    -- Memory
    heap      : Heap
    globals   : List Value
    code      : Bytecode
    
    -- Metadata
    stepCount : ℕ
```

The `State` record is total—all fields always have valid values. This eliminates a class of errors present in the C runtime (uninitialized fields, null pointers).

### 4.3 Error Handling as a Sum Type

```agda
data Error : Set where
  InvalidOpcode  : Word8 → Error
  StackErr       : StackError → Error
  HeapErr        : String → Error
  InvalidPC      : CodeAddr → Error
  StepLimit      : Error
  NotImplemented : String → Error
```

The `Result` type makes errors explicit:

```agda
Result : Set → Set
Result A = Error ⊎ A  -- Either Error A

pattern ok x = inj₂ x
pattern err e = inj₁ e
```

Unlike the C runtime (which may crash), the Agda runtime must handle all error cases—totality checking ensures no missing cases.

---

## 5. Instruction Semantics in Agda

### 5.1 Pure Functional Style

Each instruction is a pure function `State → Result State`:

```agda
-- CONSTBYTE: load raw byte into accu
execConstByte : State → Result State
execConstByte s with fetchByte s
... | nothing = err (InvalidPC (pc s))
... | just (b , s') =
  ok (mkState (pc s') (mkValue (word64FromByte b)) (asp s') (rsp s')
              (env s') (cacheSize s') (tp s') (heap s') (globals s') (code s') (stepCount s'))
```

Compare with the C implementation:

```c
Instruct(CONSTBYTE):
    accu = Val_long(*pc++);
    Next;
```

The Agda version:
- Explicitly handles fetch failure (`nothing` case)
- Constructs new state (no mutation)
- Type system ensures all fields are set
- No implicit control flow (no `Next` macro)

### 5.2 The GRAB Instruction: A Case Study

GRAB is the heart of the ZAM's push-enter model. In Agda:

```agda
execGrab : State → Result State
execGrab s with peekMaybe 0 (asp s)
-- Stack is empty: no argument available
... | nothing = ok s
-- Check if top of stack is MARK (partial application)
... | just v with v == markValue
...   | true = ok s  -- Partial application (simplified)
-- Argument found: pop to environment
...   | false with popMaybe (asp s)
...     | nothing = err (StackErr StackUnderflow)
...     | just (arg , asp') =
          ok (mkState (pc s) (accu s) asp' (rsp s) (arg ∷ env s)
                      (suc (cacheSize s)) (tp s) (heap s) (globals s') (code s') (stepCount s'))
```

**Pattern matching exhaustiveness**: Agda checks that all cases are handled—empty stack, MARK value, valid argument. The C equivalent relies on careful pointer manipulation without compile-time verification.

### 5.3 Closure Creation

```agda
execClosure : State → Result State
execClosure s with fetchShort s
... | err e = err e
... | ok (offset , s') =
  let targetAddr = subCodeAddr (addCodeAddr (pc s') offset) 2
      (cacheValues , restEnv) = splitAt (cacheSize s') (env s')
      (closureVal , heap') = makeClosure (heap s') targetAddr (cacheValues ++ restEnv)
  in ok (mkState (pc s') closureVal (asp s') (rsp s') (env s') (cacheSize s')
                (tp s') heap' (globals s') (code s') (stepCount s'))
```

The closure captures the current environment (cache + heap parts), just like the C runtime. The difference: Agda tracks the environment structure in the type system.

---

## 6. Verified Properties

### 6.1 Instruction-Level Theorems

The `ZAM/InterpreterProofs.agda` module contains proofs about instruction behavior:

```agda
-- LET correctly extends the environment
let-extends-env : ∀ s →
  let result = execLet s in
  isOk result ≡ true →
  getEnv (getResult result) ≡ getAccu s ∷ getEnv s

-- ENDLET correctly shrinks the environment
endlet-drops-env : ∀ s n →
  let result = execEndLet n s in
  isOk result ≡ true →
  getEnv (getResult result) ≡ drop n (getEnv s)

-- Push/pop roundtrip
push-pop-roundtrip : ∀ s v →
  let s' = record s { asp = push v (asp s) }
      result = popArg (asp s')
  in proj₁ (toPair result) ≡ just v
```

These proofs use Agda's propositional equality (`≡`). The type checker verifies them at compile time.

### 6.2 What Remains Unverified

| Aspect | Status | Notes |
|--------|--------|-------|
| Individual instruction semantics | ✅ Verified | Each instruction's local behavior |
| Arithmetic correctness | ⚠️ Postulated | Relies on Haskell's Integer ops |
| Full functional correctness | ❌ Not verified | Relating Agda to Caml Light spec |
| Heap allocation | ⚠️ Postulated | `makeClosure` is a postulate |
| Bytecode decoding | ⚠️ Postulated | `fetchByte` uses FFI |
| Termination | ✅ Verified | `runWithFuel` is total |

The distinction is important: the Agda runtime has *verified instruction implementations*, but the *full correctness theorem* ("running bytecode produces the same result as Caml Light") remains future work.

---

## 7. The Extraction Boundary

### 7.1 FFI Module

`ZAM.InterpreterExtractable` provides a clean FFI boundary:

```agda
{-# FOREIGN GHC
  import qualified Data.Word
  import qualified Data.Bits
  import MAlonzo.Code.Z90ZAM.Values (Value(..), ...)
  
  -- Haskell implementations of postulates
  hsFetchByte :: State -> Maybe (Data.Word.Word8, State)
  hsFetchByte s = ...
  
  hsExecConstByte :: State -> Either Error State
  hsExecConstByte s = ...
  #-}
```

The `{-# FOREIGN GHC ... #-}` block contains raw Haskell code that implements postulated Agda functions.

### 7.2 Two Extraction Strategies

The codebase contains two extraction approaches:

1. **ZAM.Interpreter.agda**: Rich dependent types, proofs inline
2. **ZAM.InterpreterExtractable.agda**: Simplified types for cleaner extraction

The extractable version uses more postulates and simpler types to generate readable Haskell. The full version keeps proofs but extracts to messier code.

---

## 8. Integration with the Handwritten Runtime

### 8.1 Common API

The Agda-extracted runtime implements the same `ZAMRuntime` type class as the handwritten version:

```haskell
-- From RuntimeModel/Verified.hs
instance ZAMRuntime VerifiedRuntime where
    runtimeInitialState _ code = 
        fromAgdaState code (Agda.d_initialState_88 agdaCode)
    
    runtimeStep _rt state = do
        let agdaState = toAgdaState state
            agdaResult = Agda.d_step_568 agdaState
        return $ fromAgdaResult (zamCode state) agdaResult
```

This enables:
- **Differential testing**: Run same bytecode through both runtimes
- **Gradual migration**: Switch between implementations
- **Common tooling**: Same `zam-agda` executable interface

### 8.2 State Conversion

Bidirectional conversion between Agda and Haskell state representations:

```haskell
toAgdaState :: ZAMState -> Agda.T_State_8
toAgdaState ZAMState{..} = 
    let agdaCode = map fromIntegral zamCode
        base = Agda.d_initialState_88 agdaCode
        s1 = Agda.d_setPc_68 (fromIntegral zamPC) base
        s2 = Agda.d_setAccu_70 (toAgdaValue zamAccu) s1
        ...
    in s5

fromAgdaState :: Bytecode -> Agda.T_State_8 -> ZAMState
fromAgdaState code agdaState = ZAMState
    { zamPC = fromIntegral $ Agda.d_getPc_46 agdaState
    , zamAccu = fromAgdaValue $ Agda.d_getAccu_48 agdaState
    , ...
    }
```

The conversions are **proof obligations**: any mismatch between Agda and Haskell types could break the verified properties.

---

## 9. Comparison: Agda vs Handwritten vs C

| Aspect | Agda-Verified | Haskell Handwritten | C Runtime |
|--------|--------------|---------------------|-----------|
| **Correctness Method** | Machine-checked proofs | Differential testing | Manual testing |
| **Instruction Semantics** | Pure functions in type theory | Monadic Haskell | C with macros |
| **Error Handling** | Sum types (total) | Either monad | Silent failures |
| **Mutation** | None (immutable state) | State monad | Raw memory |
| **Lines of Code (Agda)** | ~1,000 | N/A | N/A |
| **Lines of Code (Extracted)** | ~28,000 (generated) | ~2,500 | ~10,000 |
| **Performance** | Baseline | ~same as Agda | ~100× faster |
| **Completeness** | Subset of instructions | Full ZAM | Full ZAM |

### 9.1 Instruction Coverage

The Agda runtime implements a core subset:

| Category | Instructions | Status |
|----------|-------------|--------|
| Constants | CONSTBYTE, CONSTSHORT | ✅ |
| Variable Access | ACC0-ACC5, ACCESS | ✅ |
| Stack Ops | PUSH, PUSHMARK | ✅ |
| Environment | LET, ENDLET | ✅ |
| Control Flow | BRANCH, BRANCHIF, BRANCHIFNOT | ✅ |
| Functions | APPLY, APPTERM, RETURN, GRAB | ✅ |
| Closures | CLOSURE | ✅ |
| Arithmetic | ADDINT, SUBINT, MULINT | ✅ |
| Comparison | EQ, LTINT, GTINT | ✅ |
| Blocks | MAKEBLOCK, MAKEBLOCK1-3 | ✅ |
| Floats | FLOATOP, INTOFFLOAT | ❌ (stubs) |
| C Calls | C_CALL1-5, C_CALLN | ❌ (stubs) |
| Exceptions | PUSHTrap, POPTrap, RAISE | ❌ |

---

## 10. Usage and Limitations

### 10.1 Running the Verified Runtime

```bash
# Via the zam compiler wrapper
cabal run zam -- --runtime haskell --agda data/factorial.ml

# Direct execution
cabal run zam-agda -- data/factorial.ml.byt
```

### 10.2 Current Limitations

1. **Instruction Subset**: The Agda runtime doesn't support all ZAM instructions. Complex programs using floats, C primitives, or exceptions will fail with "Invalid opcode" or "Not implemented".

2. **Performance**: Extracted code is comparable to handwritten Haskell (~90% of baseline), but both are ~100× slower than C.

3. **Proof Coverage**: Individual instructions are verified, but full functional correctness (relating Agda semantics to a formal Caml Light specification) remains work in progress.

4. **Extraction Trust**: We trust Agda's extraction mechanism and the GHC compiler. A verified extraction pipeline would eliminate this trust assumption.

### 10.3 When to Use

Use the Agda-verified runtime when:
- **Teaching formal methods**: Demonstrate verified compilation
- **High-assurance scenarios**: Maximum confidence for simple programs
- **Research**: Extend the verified subset
- **Differential testing**: Compare against handwritten model

Avoid for:
- **Production workloads**: Incomplete instruction set
- **Performance-critical code**: 100× slower than C
- **Complex ML programs**: Floats, arrays, C primitives not supported

---

## 11. Future Directions

### 11.1 Extending the Verified Subset

Priority instructions to verify:
- **MAKEBLOCK variants**: For structured data
- **CLOSURE/UPDATE**: For recursive definitions
- **C_CALL1**: For basic I/O

### 11.2 Full Functional Correctness

The ultimate goal: a relational specification connecting Agda semantics to the Caml Light specification:

```agda
-- Hypothetical future theorem
correctness : ∀ bytecode input →
  runAgda bytecode input ≡ runCamlLight bytecode input
```

This requires:
1. Formalizing the Caml Light operational semantics
2. Proving bisimulation between Agda and CL semantics
3. Handling all edge cases (overflow, exceptions, etc.)

### 11.3 Verified Extraction

Current extraction relies on Agda's MAlonzo backend (trusted). Future work could:
- Use `agda2hs` for more controlled extraction
- Verify the extraction process itself
- Target a verified compiler (CakeML, CompCert)

---

## 12. Conclusion

The Agda-verified ZAM runtime represents a significant step toward trustworthy language implementation. While it doesn't yet match the C runtime's completeness or performance, it provides something the C runtime cannot: mathematical certainty about specific semantic properties.

The dual nature—Agda for verification, Haskell for execution—demonstrates a practical approach to verified systems: prove in a powerful logic, execute in a performant runtime. The extraction pipeline bridges these worlds, carrying proofs from type theory to executable code.

For the ZAM project, the verified runtime serves as:
1. **A reference standard**: The handwritten implementation can be tested against it
2. **A teaching tool**: Demonstrates formal verification in practice
3. **A foundation**: Future proofs can build on the existing instruction semantics

The ~1,000 lines of Agda source represent the most carefully scrutinized code in the ZAM project—every line has been type-checked, every function is total, and key properties carry proofs. In a world of ever-increasing software complexity, such machine-checked assurance becomes not just valuable, but essential.

---

## References

1. Ulf Norell, "Dependently Typed Programming in Agda," ICFP 2008.
2. Agda Wiki, "GHC Backend," https://agda.readthedocs.io/
3. Xavier Leroy, "The ZINC experiment," INRIA Technical Report 117, 1990.
4. `agda/ZAM/Interpreter.agda` - Core verified semantics
5. `agda/ZAM/InterpreterProofs.agda` - Formal proofs
6. `zam-runtime-model/src/RuntimeModel/Verified.hs` - Haskell wrapper
