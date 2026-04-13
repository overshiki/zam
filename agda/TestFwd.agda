module TestFwd where

open import Data.Bool using (Bool; true; false)

f : Bool → Bool
f true = g true
f false = false

postulate g : Bool → Bool
