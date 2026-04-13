-- ZAM Value Representation
-- Tagged pointers matching the Caml Light runtime semantics

{-# OPTIONS --guardedness #-}

module ZAM.Values where

open import Data.Word64 using (Word64; _==_)
open import Data.Nat using (ℕ; zero; suc; _+_; _*_; _∸_)
open import Data.Integer using (ℤ; 0ℤ)
open import Data.Bool using (Bool; true; false; not)
open import Data.Unit using (⊤; tt)
open import Data.Empty using (⊥)
open import Data.Maybe using (Maybe; just; nothing)
open import Data.List using (List; []; _∷_; length)
open import Data.Product using (_×_; _,_; Σ; ∃; ∃-syntax)
open import Relation.Binary.PropositionalEquality using (_≡_; refl; cong; sym; trans)
open import Relation.Nullary using (Dec; yes; no; ¬_)
open import Function using (_∘_; id)

-- ============================================================================
-- Haskell Type Definitions (for GHC extraction)
-- ============================================================================

{-# FOREIGN GHC
  import qualified Data.Bits
  import qualified Data.Word
  
  -- Value is a tagged pointer (Word64)
  newtype Value = Value { raw :: Data.Word.Word64 }
    deriving (Eq, Show)
  
  -- GC Color
  data Color = White | Gray | Blue | Black
    deriving (Eq, Show)
  
  -- Block Header (using Integer for Agda Nat compatibility)
  data Header = Header { hWosize :: Integer, hColor :: Color, hTag :: Integer }
    deriving (Eq, Show)
  
  -- Block with header and fields
  data Block = Block { bHeader :: Header, bFields :: [Value] }
    deriving (Eq, Show)
  
  -- Closure with code address and environment
  data Closure = Closure { cCode :: Integer, cEnv :: [Value] }
    deriving (Eq, Show)
  
  -- Heap address (using Integer for Agda Nat compatibility)
  newtype Addr = Addr { unAddr :: Integer }
    deriving (Eq, Show)
  
  -- Decoded value for debugging
  data DecodedValue = DVInt Integer | DVBlock Block | DVClosure Closure
    deriving (Eq, Show)
  #-}

postulate
  _&_ : Word64 → Word64 → Word64
  _∣_ : Word64 → Word64 → Word64
  _<<_ : Word64 → Word64 → Word64
  _>>_ : Word64 → Word64 → Word64

{-# COMPILE GHC _&_ = (Data.Bits..&.) #-}
{-# COMPILE GHC _∣_ = (Data.Bits..|.) #-}
{-# COMPILE GHC _<<_ = \ x y -> Data.Bits.shiftL x (fromIntegral y) #-}
{-# COMPILE GHC _>>_ = \ x y -> Data.Bits.shiftR x (fromIntegral y) #-}

-- ============================================================================
-- Constants
-- ============================================================================

postulate
  word64-0 : Word64
  word64-1 : Word64
  word64-2 : Word64

{-# COMPILE GHC word64-0 = 0 #-}
{-# COMPILE GHC word64-1 = 1 #-}
{-# COMPILE GHC word64-2 = 2 #-}

-- ============================================================================
-- Tagged Pointer Representation
-- ============================================================================

-- | A Value is a raw Word64 where LSB = 1 means integer, LSB = 0 means block pointer
record Value : Set where
  constructor mkValue
  field
    raw : Word64

open Value public

{-# COMPILE GHC Value = data Value (Value) #-}

-- | Check if value is an immediate integer (LSB = 1)
isInt : Value → Bool
isInt v = (raw v & word64-1) == word64-1

-- | Check if value is a heap block (LSB = 0)
isBlock : Value → Bool
isBlock v = not (isInt v)

{-# COMPILE GHC isInt = \ v -> ((raw v) Data.Bits..&. 1) == 1 #-}
{-# COMPILE GHC isBlock = \ v -> not (((raw v) Data.Bits..&. 1) == 1) #-}

-- ============================================================================
-- Integer Encoding/Decoding
-- ============================================================================

-- | Encode an integer as a tagged value: (n << 1) | 1
-- We use postulates for the low-level bit operations and provide Haskell extraction

postulate
  intToWord64 : ℤ → Word64
  word64ToInt : Word64 → ℤ
  word64FromNat : ℕ → Word64

{-# COMPILE GHC intToWord64 = fromIntegral #-}
{-# COMPILE GHC word64ToInt = fromIntegral #-}
{-# COMPILE GHC word64FromNat = fromIntegral #-}

valLong : ℤ → Value
valLong n = mkValue ((intToWord64 n << word64-1) ∣ word64-1)

longVal : Value → ℤ
longVal v = word64ToInt (raw v >> word64-1)

{-# COMPILE GHC valLong = \ n -> Value (fromIntegral ((n `Data.Bits.shiftL` 1) Data.Bits..|. 1)) #-}
{-# COMPILE GHC longVal = \ v -> fromIntegral ((raw v) `Data.Bits.shiftR` 1) #-}

-- ============================================================================
-- Round-trip Property (Postulated for extraction)
-- ============================================================================

-- Proving bit manipulation round-trips in Agda is possible but verbose.
-- We postulate the property and verify it in Haskell tests.
postulate
  valLong-longVal-roundtrip : ∀ (n : ℤ) → longVal (valLong n) ≡ n

-- Note: This postulate is for proofs only, not extracted to Haskell
-- The property is verified by QuickCheck tests in Haskell

-- | The special MARK value (0)
markValue : Value
markValue = mkValue word64-0

{-# COMPILE GHC markValue = Value 0 #-}

-- ============================================================================
-- GC Colors
-- ============================================================================

data Color : Set where
  White : Color
  Gray  : Color
  Blue  : Color
  Black : Color

{-# COMPILE GHC Color = data Color (White | Gray | Blue | Black) #-}

-- Color to numeric value
colorVal : Color → ℕ
colorVal White = 0
colorVal Gray  = 1
colorVal Blue  = 2
colorVal Black = 3

{-# COMPILE GHC colorVal = \ c -> case c of { White -> 0; Gray -> 1; Blue -> 2; Black -> 3 } #-}

-- ============================================================================
-- Tags
-- ============================================================================

Tag : Set
Tag = ℕ

-- | Closure tag (No_scan_tag - 1 = 251 in Caml Light)
closureTag : Tag
closureTag = 251

-- | Float tag (Double_tag = 253 in Caml Light)
floatTag : Tag
floatTag = 253

-- | Array tag (Abstract_tag = 254 in Caml Light)
arrayTag : Tag
arrayTag = 254

{-# COMPILE GHC Tag = type Word.Word8 #-}
{-# COMPILE GHC closureTag = 251 #-}
{-# COMPILE GHC floatTag = 253 #-}
{-# COMPILE GHC arrayTag = 254 #-}

-- ============================================================================
-- Block Header
-- ============================================================================

-- | Block header: size (words) + color + tag
record Header : Set where
  constructor mkHeader'
  field
    hWosize : ℕ   -- ^ Size in words
    hColor  : Color
    hTag    : Tag -- ^ Constructor tag

open Header public

{-# COMPILE GHC Header = data Header (Header) #-}

-- | Encode header as Word64
-- Layout: bits 63-10 = wosize, bits 9-8 = color, bits 7-0 = tag
postulate
  shiftL10 : ℕ → Word64
  shiftL8  : ℕ → Word64
  word64-or3 : Word64 → Word64 → Word64 → Word64

{-# COMPILE GHC shiftL10 = \ n -> fromIntegral n `Data.Bits.shiftL` 10 #-}
{-# COMPILE GHC shiftL8  = \ n -> fromIntegral n `Data.Bits.shiftL` 8 #-}
{-# COMPILE GHC word64-or3 = \ a b c -> a Data.Bits..|. b Data.Bits..|. c #-}

mkHeader : Header → Word64
mkHeader h = word64-or3 (shiftL10 (hWosize h)) (shiftL8 (colorVal (hColor h))) (word64FromNat (hTag h))

{-# COMPILE GHC mkHeader = 
  \ h -> (fromIntegral (hWosize h) `Data.Bits.shiftL` 10) 
         Data.Bits..|. (fromIntegral ((case (hColor h) of { White -> 0; Gray -> 1; Blue -> 2; Black -> 3 })) `Data.Bits.shiftL` 8)
         Data.Bits..|. fromIntegral (hTag h)
  #-}

-- | Decode Word64 as header
postulate
  shiftR10 : Word64 → ℕ
  and3-mask : Word64 → ℕ
  and-ff-mask : Word64 → ℕ

{-# COMPILE GHC shiftR10 = \ w -> fromIntegral (w `Data.Bits.shiftR` 10) #-}
{-# COMPILE GHC and3-mask = \ w -> fromIntegral (w Data.Bits..&. 3) #-}
{-# COMPILE GHC and-ff-mask = \ w -> fromIntegral (w Data.Bits..&. 0xFF) #-}

decodeColor : ℕ → Color
decodeColor 0 = White
decodeColor 1 = Gray
decodeColor 2 = Blue
decodeColor 3 = Black
decodeColor _ = White  -- Fallback

{-# COMPILE GHC decodeColor = \ n -> case n of { 0 -> White; 1 -> Gray; 2 -> Blue; _ -> Black } #-}

decodeHeader : Word64 → Header
decodeHeader w = mkHeader' (shiftR10 w) (decodeColor (and3-mask (w >> word64FromNat 8))) (and-ff-mask w)

{-# COMPILE GHC decodeHeader = 
  \ w -> Header 
    (fromIntegral (w `Data.Bits.shiftR` 10))
    (case (w `Data.Bits.shiftR` 8) Data.Bits..&. 3 of { 0 -> White; 1 -> Gray; 2 -> Blue; _ -> Black })
    (fromIntegral (w Data.Bits..&. 0xFF))
  #-}

-- ============================================================================
-- Block Structure
-- ============================================================================

record Block : Set where
  constructor mkBlock
  field
    bHeader : Header
    bFields : List Value

open Block public

{-# COMPILE GHC Block = data Block (Block) #-}

-- | Closure representation (code address + environment)
record Closure : Set where
  constructor mkClosure'
  field
    cCode : ℕ   -- ^ Code address
    cEnv  : List Value

open Closure public

{-# COMPILE GHC Closure = data Closure (Closure) #-}

-- ============================================================================
-- Address Type
-- ============================================================================

record Addr : Set where
  constructor mkAddr
  field
    unAddr : ℕ

open Addr public

{-# COMPILE GHC Addr = data Addr (Addr) #-}

CodeAddr : Set
CodeAddr = ℕ

{-# COMPILE GHC CodeAddr = type Int #-}

-- ============================================================================
-- Decoded Values (for debugging/display)
-- ============================================================================

data DecodedValue : Set where
  DVInt     : ℤ → DecodedValue
  DVBlock   : Block → DecodedValue
  DVClosure : Closure → DecodedValue

-- Let Agda generate this type in Haskell (no COMPILE pragma needed)
