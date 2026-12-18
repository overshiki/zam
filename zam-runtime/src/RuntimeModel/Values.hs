{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE RecordWildCards #-}

module RuntimeModel.Values (
    -- * Value type
    Value(..),
    
    -- * Value classification
    isInt, isBlock,
    
    -- * Integer encoding/decoding
    valLong, longVal,
    
    -- * Block headers
    Header(..), Color(..), Tag,
    mkHeader, decodeHeader,
    
    -- * Block structure
    Block(..), Closure(..),
    
    -- * Address type
    Addr(..), CodeAddr,
    addrValue, blockAddr,
    
    -- * Decoded values
    DecodedValue(..), decodeValue,
    
    -- * Float support
    floatTag, doubleWosize, doubleToBits, bitsToDouble,
    
    -- * Constants
    closureTag, closureWosize, markValue, noScanTag
) where

import Data.Word (Word8, Word64)
import Data.Int (Int64)
import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import GHC.Float (castDoubleToWord64, castWord64ToDouble)

-- | Tagged pointer representation matching C runtime
-- LSB = 1 means immediate integer
-- LSB = 0 means heap pointer (block)
newtype Value = Value { unValue :: Word64 }
    deriving (Eq, Ord)

instance Show Value where
    show v
        | isInt v   = "I#" ++ show (longVal v)
        | otherwise = "B#" ++ show (unValue v)

-- | Check if value is an immediate integer (LSB = 1)
isInt :: Value -> Bool
isInt (Value v) = v .&. 1 == 1

-- | Check if value is a heap block (LSB = 0)
isBlock :: Value -> Bool
isBlock = not . isInt

-- | Encode integer as tagged value: (n << 1) | 1
valLong :: Int -> Value
valLong n = Value (fromIntegral (n `shiftL` 1) .|. 1)

-- | Decode tagged value as integer: v >> 1 with sign extension
-- In Caml Light, integers are signed, so we need to handle negative values correctly
longVal :: Value -> Int
longVal (Value v) = 
    -- Convert Word64 to Int64 first (to handle sign), then shift
    fromIntegral (fromIntegral v `shiftR` 1 :: Int64)

-- | GC colors
data Color = White | Gray | Blue | Black
    deriving (Eq, Show, Ord)

-- | Constructor tag
type Tag = Word8

-- | Block header (matching C layout)
-- Layout for 64-bit:
--   bits 63-10: wosize (size in words)
--   bits 9-8:   color
--   bits 7-0:   tag
data Header = Header {
    hWosize :: Int,      -- ^ Size in words
    hColor  :: Color,    -- ^ GC color
    hTag    :: Tag       -- ^ Constructor tag
} deriving (Eq, Show)

-- | Encode header as Word64
mkHeader :: Header -> Word64
mkHeader Header{..} = 
    (fromIntegral hWosize `shiftL` 10) .|.
    (colorVal `shiftL` 8) .|.
    fromIntegral hTag
  where
    colorVal = case hColor of
        White -> 0
        Gray  -> 1
        Blue  -> 2
        Black -> 3

-- | Decode Word64 as header
decodeHeader :: Word64 -> Header
decodeHeader w = Header {
    hWosize = fromIntegral (w `shiftR` 10),
    hColor = case (w `shiftR` 8) .&. 3 of
        0 -> White
        1 -> Gray
        2 -> Blue
        3 -> Black
        _ -> error "impossible",
    hTag = fromIntegral (w .&. 0xFF)
}

-- | Block structure
data Block = Block {
    bHeader :: Header,
    bFields :: [Value]
} deriving (Eq, Show)

-- | Closure representation
data Closure = Closure {
    cCode :: CodeAddr,
    cEnv  :: [Value]
} deriving (Eq, Show)

-- | Heap address
newtype Addr = Addr { unAddr :: Int }
    deriving (Eq, Ord, Show, Enum)

-- | Code address (PC)
type CodeAddr = Int

-- | Decoded value
data DecodedValue
    = DVInt Int
    | DVFloat Double
    | DVBlock Block
    | DVClosure Closure
    deriving (Eq, Show)

-- | Float tag (@Double_tag@ = @No_scan_tag + 2@ in mlvalues.h).  A float is a
-- heap block of one word holding the IEEE-754 bits, at or above
-- 'noScanTag', so the collector copies it verbatim and never scans it.
floatTag :: Tag
floatTag = 254

-- | Size of a float block in words (@Double_wosize@; one 64-bit word here).
doubleWosize :: Int
doubleWosize = 1

-- | The single raw word of a 'floatTag' block for a double (@copy_double@ in
-- mlvalues.h).  Only valid as a field of a 'floatTag' block: a raw double is
-- not a 'Value' the rest of the runtime may hold.
doubleToBits :: Double -> Value
doubleToBits = Value . castDoubleToWord64

-- | Read the double back out of a 'floatTag' block's field.
bitsToDouble :: Value -> Double
bitsToDouble (Value w) = castWord64ToDouble w

-- | Decode a value given the heap context
-- Note: This is a simplified version - in full model would lookup in heap
decodeValue :: Value -> DecodedValue
decodeValue val
    | isInt val = DVInt (longVal val)
    | otherwise = DVBlock (Block (Header 0 White 0) [])  -- Placeholder

-- | Special MARK value on argument stack (value 0)
markValue :: Value
markValue = Value 0

-- | Closure tag (No_scan_tag - 1 = 251)
closureTag :: Tag
closureTag = 251

-- | Closure size in words (2: code pointer + environment)
closureWosize :: Int
closureWosize = 2

-- | Lowest tag of a block the collector must not scan (@No_scan_tag@ in
-- mlvalues.h): abstract 252, string 253, double 254, final 255.  Blocks with a
-- smaller tag are tuples, records, arrays and closures, whose fields are
-- values; blocks at or above this tag hold arbitrary words and are copied
-- verbatim by the minor collector.
noScanTag :: Tag
noScanTag = 252

-- | The value that points at a block whose header lives at the given address
-- (@Val_hp@ in mlvalues.h, @addr * 2@).
addrValue :: Addr -> Value
addrValue (Addr a) = Value (fromIntegral a `shiftL` 1)

-- | The address a block value points at, inverse of 'addrValue'.  Only
-- meaningful for values that are blocks ('isBlock').
blockAddr :: Value -> Addr
blockAddr (Value v) = Addr (fromIntegral (v `shiftR` 1))
