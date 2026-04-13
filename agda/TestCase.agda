module TestCase where
open import Data.Maybe using (Maybe; nothing; just)
open import Data.Nat using (ℕ)
open import Function using (case_of_)

f : Maybe ℕ → ℕ
f m = case m of
  nothing → 0
  just n → n
