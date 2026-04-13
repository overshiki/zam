-- ZAM Interpreter Proofs
-- Key properties of instruction semantics

{-# OPTIONS --guardedness #-}

module ZAM.InterpreterProofs where

open import Data.Nat using (ℕ; zero; suc; _+_; _∸_)
open import Data.Integer using (ℤ; 0ℤ)
open import Data.Bool using (Bool; true; false)
open import Data.Maybe using (Maybe; just; nothing)
open import Data.List using (List; []; _∷_; length; drop)
open import Data.Product using (_×_; _,_; proj₁; proj₂)
open import Data.Sum using (_⊎_; inj₁; inj₂)
open import Relation.Binary.PropositionalEquality using (_≡_; refl; cong; sym; trans; subst)

open import ZAM.Values
  using (Value; mkValue; raw; valLong; longVal; markValue)
open import ZAM.Stack
  using (Stack; empty; _▷_; push; pop; peek; popMaybe; peekMaybe; size; pop-push)
open import ZAM.Heap using (Heap; emptyHeap)
open import ZAM.Interpreter

-- ============================================================================
-- Helper Lemmas
-- ============================================================================

-- Lemma: Fetching a byte doesn't change most of the state
fetchByte-preserves : ∀ (s : State) (b : Word8) (s' : State)
  → fetchByte s ≡ ok (b , s')
  → asp s' ≡ asp s × rsp s' ≡ rsp s × env s' ≡ env s × cacheSize s' ≡ cacheSize s × 
    heap s' ≡ heap s × globals s' ≡ globals s × code s' ≡ code s
fetchByte-preserves s b s' eq = refl , refl , refl , refl , refl , refl , refl

-- Lemma: Fetching a short doesn't change most of the state  
fetchShort-preserves : ∀ (s : State) (w : ℤ) (s' : State)
  → fetchShort s ≡ ok (w , s')
  → asp s' ≡ asp s × rsp s' ≡ rsp s × env s' ≡ env s × cacheSize s' ≡ cacheSize s × 
    heap s' ≡ heap s × globals s' ≡ globals s × code s' ≡ code s
fetchShort-preserves s w s' eq = refl , refl , refl , refl , refl , refl , refl

-- ============================================================================
-- CONSTBYTE Correctness
-- ============================================================================

-- Theorem: CONSTBYTE sets accu to the fetched byte value
constByte-sets-accu : ∀ (s : State) (b : Word8) (s' : State)
  → fetchByte s ≡ ok (b , s')
  → execConstByte s ≡ ok s''
  → accu s'' ≡ mkValue (word64FromByte b)
constByte-sets-accu s b s' fetch-ok exec-ok with fetchByte s
... | err _ = λ ()
... | ok (b' , s'') = λ refl → λ {refl → refl}

-- ============================================================================
-- ACCESS Correctness
-- ============================================================================

-- Theorem: ACCESS n reads env[n] when n is in bounds
access-reads-env : ∀ (s : State) (n : ℕ) (v : Value)
  → getEnv n (env s) ≡ just v
  → execAccess n s ≡ ok (mkState (pc s) v (asp s) (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s))
access-reads-env s n v env-ok with getEnv n (env s)
... | nothing = λ ()
... | just v' = λ {refl → refl}

-- ============================================================================
-- LET Correctness
-- ============================================================================

-- Theorem: LET extends env with accu
let-extends-env : ∀ (s : State) (s' : State)
  → execLet s ≡ ok s'
  → env s' ≡ accu s ∷ env s
let-extends-env s s' exec-ok with execLet s
... | err _ = λ ()
... | ok s'' = λ {refl → refl}

-- Theorem: LET increases cacheSize by 1
let-increases-cache : ∀ (s : State) (s' : State)
  → execLet s ≡ ok s'
  → cacheSize s' ≡ suc (cacheSize s)
let-increases-cache s s' exec-ok with execLet s
... | err _ = λ ()
... | ok s'' = λ {refl → refl}

-- ============================================================================
-- ENDLET Correctness
-- ============================================================================

-- Theorem: ENDLET n removes n elements from env
endlet-drops-env : ∀ (s : State) (n : ℕ) (s' : State)
  → execEndLet n s ≡ ok s'
  → env s' ≡ drop n (env s)
endlet-drops-env s n s' exec-ok with execEndLet n s
... | err _ = λ ()
... | ok s'' = λ {refl → refl}

-- Theorem: ENDLET n decreases cacheSize by n
endlet-decreases-cache : ∀ (s : State) (n : ℕ) (s' : State)
  → execEndLet n s ≡ ok s'
  → cacheSize s' ≡ cacheSize s ∸ n
endlet-decreases-cache s n s' exec-ok with execEndLet n s
... | err _ = λ ()
... | ok s'' = λ {refl → refl}

-- ============================================================================
-- PUSH/POP Correctness (Stack Invariant)
-- ============================================================================

-- Theorem: Push then pop returns original state
push-pop-roundtrip : ∀ (s : State) (v : Value)
  → let s1 = mkState (pc s) (accu s) (push v (asp s)) (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s)
        s2 = mkState (pc s) (accu s) (proj₂ (pop (push v (asp s)))) (rsp s) (env s) (cacheSize s) (tp s) (heap s) (globals s) (code s) (stepCount s)
    in proj₁ (pop (push v (asp s))) ≡ v
push-push-pop-roundtrip s v = proj₁ (pop-push v (asp s))

-- ============================================================================
-- Error Handling
-- ============================================================================

-- Theorem: Pop from empty stack returns error
pop-empty-error : ∀ {A : Set} (s : Stack A 0)
  → popMaybe s ≡ nothing
pop-empty-error empty = refl

-- ============================================================================
-- State Invariants
-- ============================================================================

-- Invariant: env length equals cacheSize + heapEnvSize (simplified)
record EnvInvariant (s : State) : Set where
  field
    env-length : length (env s) ≡ cacheSize s

-- Theorem: LET preserves EnvInvariant
let-preserves-invariant : ∀ (s : State)
  → EnvInvariant s
  → execLet s ≡ ok s'
  → EnvInvariant s'
let-preserves-invariant s inv exec-ok with execLet s
... | err _ = λ ()
... | ok s' = λ {refl → record { env-length = cong suc (EnvInvariant.env-length inv) }}

-- ============================================================================
-- Instruction Composition
-- ============================================================================

-- Theorem: LET followed by ACCESS 0 returns the LET value
let-access-roundtrip : ∀ (s : State) (s1 s2 : State)
  → execLet s ≡ ok s1
  → execAccess 0 s1 ≡ ok s2
  → accu s2 ≡ accu s
let-access-roundtrip s s1 s2 let-ok access-ok 
  with execLet s | let-ok
... | ok s1' | refl 
  with execAccess 0 s1' | access-ok
... | ok s2' | refl = refl

-- ============================================================================
-- Arithmetic Correctness
-- ============================================================================

-- Postulate integer operations for now (would need to prove with actual integer ops)
postulate
  add-correct : ∀ (x y : ℤ) → longVal (valLong (x + y)) ≡ x + y
  sub-correct : ∀ (x y : ℤ) → longVal (valLong (x - y)) ≡ x - y
  mul-correct : ∀ (x y : ℤ) → longVal (valLong (x * y)) ≡ x * y

-- Theorem: ADDINT computes sum correctly (simplified)
addint-correct : ∀ (s : State) (x y : ℤ) (s' : State)
  → accu s ≡ valLong x
  → peekMaybe 0 (asp s) ≡ just (valLong y)  -- y is on top of stack
  → execAddInt s ≡ ok s'
  → accu s' ≡ valLong (x + y)
addint-correct s x y s' accu-x top-y add-ok 
  with popMaybe (asp s)
... | nothing = λ ()
... | just (y' , asp') = λ {refl → cong (λ z → valLong (x + z)) (sym {!!})}
  -- Would need to complete the proof connecting y' to y

-- ============================================================================
-- Step Monotonicity
-- ============================================================================

-- Theorem: stepCount increases by 1 after each step
step-increases-count : ∀ (s s' : State)
  → step s ≡ ok s'
  → stepCount s' ≡ suc (stepCount s)
step-increases-count s s' step-ok 
  with step s | step-ok
... | ok s'' | refl = {!!}  -- Would need to prove based on execute
