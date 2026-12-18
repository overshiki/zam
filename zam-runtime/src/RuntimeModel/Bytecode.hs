{-# LANGUAGE RecordWildCards #-}

-- |
-- Module      : RuntimeModel.Bytecode
-- Description : The @.byt@ bytecode file format shared by the compiler and the runtime
--
-- A compiled program is a single file:
--
-- > code_bytes ++ global_data ++ trailer
--
-- The trailer is 12 bytes, all big-endian:
--
-- > code_size : Word32
-- > data_size : Word32
-- > magic     : Word32   -- 0x5a414d31 = "ZAM1"
--
-- The global data section holds the initial values of the global slots that
-- @GETGLOBAL@ and @SETGLOBAL@ address: a @Word32@ slot count followed by that
-- many tagged values.  Slot 0 is reserved for the runtime and is always unit.
--
-- This format replaces the Caml Light 0.75 @CL07@ trailer, which existed only
-- so the C @camlrun@ could find the code and data sections from the end of the
-- file.
module RuntimeModel.Bytecode
    ( -- * Global values
      GlobalValue(..)
    , encodeGlobals
    , decodeGlobals
      -- * Bytecode files
    , bytecodeMagic
    , trailerSize
    , assembleBytecode
    , encodeBytecode
    , decodeBytecode
    ) where

import Data.Binary.Get
import Data.Binary.Put
import Data.Bits (shiftL, (.|.))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BSL
import Data.Word (Word8, Word32)
import GHC.Float (castDoubleToWord64, castWord64ToDouble)

import RuntimeModel.Heap (Heap, emptyHeap, heapAlloc, heapAllocDouble)
import RuntimeModel.Values (Addr(..), Value(..), valLong, addrValue)

-- ============================================================================
-- Global values
-- ============================================================================

-- | Initial value of one global slot.
data GlobalValue
    = GInt Int
    | GFloat Double
    | GAtom Int
    | GBlock Int [GlobalValue]
    deriving (Eq, Ord, Show)

intTag, floatTag, atomTag, blockTag :: Word8
intTag   = 0
floatTag = 1
atomTag  = 2
blockTag = 3

-- | Encode a global data section: the slot count followed by the slot values.
encodeGlobals :: [GlobalValue] -> BS.ByteString
encodeGlobals values = BSL.toStrict $ runPut $ do
    putWord32be (fromIntegral (length values))
    mapM_ putGlobalValue values

putGlobalValue :: GlobalValue -> Put
putGlobalValue gv = case gv of
    GInt i      -> putWord8 intTag   >> putInt64be (fromIntegral i)
    GFloat d    -> putWord8 floatTag >> putWord64be (castDoubleToWord64 d)
    GAtom t     -> putWord8 atomTag  >> putWord8 (fromIntegral t)
    GBlock t fs -> do
        putWord8 blockTag
        putWord8 (fromIntegral t)
        putWord32be (fromIntegral (length fs))
        mapM_ putGlobalValue fs

-- | Decode a global data section into runtime values.  Blocks are allocated on
-- the heap, and the value stored in the slot is the block pointer.
decodeGlobals :: BS.ByteString -> Either String ([Value], Heap)
decodeGlobals bytes = case runGetOrFail (getGlobals emptyHeap) (BSL.fromStrict bytes) of
    Left (_, off, msg) ->
        Left ("bytecode: bad global data at offset " ++ show off ++ ": " ++ msg)
    Right (rest, _, result)
        | BSL.null rest -> Right result
        | otherwise     -> Left ("bytecode: " ++ show (BSL.length rest)
                                 ++ " trailing bytes in global data")

getGlobals :: Heap -> Get ([Value], Heap)
getGlobals heap0 = do
    count <- fromIntegral <$> getWord32be
    go count heap0 []
  where
    go 0 heap acc = return (reverse acc, heap)
    go n heap acc = do
        (v, heap') <- getGlobalValue heap
        go (n - 1) heap' (v : acc)

-- | Decode one tagged value, threading the heap through any blocks it contains.
getGlobalValue :: Heap -> Get (Value, Heap)
getGlobalValue heap = do
    tag <- getWord8
    case tag of
        _ | tag == intTag -> do
            i <- getInt64be
            return (valLong (fromIntegral i), heap)
          | tag == floatTag -> do
            w <- getWord64be
            -- A float global is a boxed Double_tag block, not raw bits in a
            -- value: the bits would be indistinguishable from an integer.
            let (heap', v) = heapAllocDouble heap (castWord64ToDouble w)
            return (v, heap')
          | tag == atomTag -> do
            t <- getWord8
            return (Value ((fromIntegral t `shiftL` 2) .|. 2), heap)
          | tag == blockTag -> do
            t <- getWord8
            n <- fromIntegral <$> getWord32be :: Get Int
            (fields, heap') <- getFields n heap []
            let (addr, heap'') = heapAlloc heap' n t fields
            return (addrValue addr, heap'')
          | otherwise ->
            fail ("unknown global value tag " ++ show tag)
  where
    getFields :: Int -> Heap -> [Value] -> Get ([Value], Heap)
    getFields 0 h acc = return (reverse acc, h)
    getFields k h acc = do
        (v, h') <- getGlobalValue h
        getFields (k - 1) h' (v : acc)

-- ============================================================================
-- Bytecode files
-- ============================================================================

-- | Magic number of the @.byt@ format: @"ZAM1"@.
bytecodeMagic :: Word32
bytecodeMagic = 0x5a414d31

-- | Size of the fixed trailer in bytes: code size, data size, magic.
trailerSize :: Int
trailerSize = 12

-- | Append the trailer to already-encoded code and global data sections.
assembleBytecode :: BS.ByteString -> BS.ByteString -> BS.ByteString
assembleBytecode code dataSection = code <> dataSection <> trailer
  where
    trailer = BSL.toStrict $ runPut $ do
        putWord32be (fromIntegral (BS.length code))
        putWord32be (fromIntegral (BS.length dataSection))
        putWord32be bytecodeMagic

-- | Assemble a @.byt@ file from code bytes and global values.
encodeBytecode :: BS.ByteString -> [GlobalValue] -> BS.ByteString
encodeBytecode code globals = assembleBytecode code (encodeGlobals globals)

-- | Decode a @.byt@ file into its code bytes, the initial global slots, and the
-- heap extended with any blocks held in the global data.
decodeBytecode :: BS.ByteString -> Either String (BS.ByteString, [Value], Heap)
decodeBytecode bytes
    | len < trailerSize =
        Left "bytecode: file is shorter than the trailer"
    | magic /= bytecodeMagic =
        Left "bytecode: bad magic (expected ZAM1)"
    | codeSize + dataSize + trailerSize /= len =
        Left ("bytecode: trailer sizes " ++ show (codeSize, dataSize)
              ++ " do not match file length " ++ show len)
    | otherwise = do
        (globals, heap) <- decodeGlobals dataSection
        Right (code, globals, heap)
  where
    len = BS.length bytes
    trailer = BS.drop (len - trailerSize) bytes
    codeSize = fromIntegral (word32beAt trailer 0) :: Int
    dataSize = fromIntegral (word32beAt trailer 4) :: Int
    magic = word32beAt trailer 8
    code = BS.take codeSize bytes
    dataSection = BS.take dataSize (BS.drop codeSize bytes)

word32beAt :: BS.ByteString -> Int -> Word32
word32beAt bs off =
    (fromIntegral (BS.index bs off)     `shiftL` 24)
    .|. (fromIntegral (BS.index bs (off + 1)) `shiftL` 16)
    .|. (fromIntegral (BS.index bs (off + 2)) `shiftL` 8)
    .|.  fromIntegral (BS.index bs (off + 3))
