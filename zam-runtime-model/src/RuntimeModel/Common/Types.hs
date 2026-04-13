{-# LANGUAGE RecordWildCards #-}

-- | Common types shared between handwritten and verified ZAM runtimes

module RuntimeModel.Common.Types (
    -- * Core types
    Value(..),
    Addr(..),
    Block(..),
    Header(..),
    Closure(..),
    
    -- * Runtime types
    ZAMState(..),
    ZAMError(..),
    Bytecode,
    Stack,
    Env,
    
    -- * Result type
    Result,
    
    -- * Value operations
    mkInt,
    mkBlock,
    isInt,
    isBlock,
    getInt,
    
    -- * Pretty printing
    ppValue,
    ppError,
) where

import Data.Word (Word8, Word64)
import Data.Int (Int64)
import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import Text.Printf (printf)

-- ============================================================================
-- Value Representation (Tagged pointers)
-- ============================================================================

-- | A Value is a Word64 with the least significant bit as a tag:
--   - Tag = 1: Integer value (stored in upper 63 bits)
--   - Tag = 0: Pointer to heap block
newtype Value = Value { unValue :: Word64 }
    deriving (Eq, Ord)

instance Show Value where
    show v = show (ppValue v)

-- | Heap address
newtype Addr = Addr { unAddr :: Word64 }
    deriving (Eq, Show, Ord)

-- | Block header (size, color, tag)
data Header = Header
    { hWosize :: Int      -- ^ Size in words
    , hColor  :: Color    -- ^ GC color
    , hTag    :: Word8    -- ^ Block tag
    } deriving (Eq, Show)

-- | GC colors
data Color = White | Gray | Black
    deriving (Eq, Show)

-- | Heap block (header + fields)
data Block = Block
    { bHeader :: Header
    , bFields :: [Value]
    } deriving (Eq, Show)

-- | Closure (code pointer + environment)
data Closure = Closure
    { cCode :: Int    -- ^ Code address
    , cEnv  :: Env    -- ^ Free variables
    } deriving (Eq, Show)

-- ============================================================================
-- Runtime Types
-- ============================================================================

-- | Bytecode is a list of bytes
type Bytecode = [Word8]

-- | Stack of values
type Stack = [Value]

-- | Environment (local variables)
type Env = [Value]

-- | ZAM machine state
data ZAMState = ZAMState
    { zamPC         :: Int        -- ^ Program counter
    , zamAccu       :: Value      -- ^ Accumulator register
    , zamStack      :: Stack      -- ^ Argument stack
    , zamEnv        :: Env        -- ^ Local environment
    , zamReturnStack :: [(Int, Env, Int)]  -- ^ Return stack: (PC, env, cacheSize)
    , zamCacheSize  :: Int        -- ^ Cache size for GRAB
    , zamHeap       :: [(Addr, Block)]  -- ^ Simple heap representation
    , zamGlobals    :: [Value]    -- ^ Global variables
    , zamCode       :: Bytecode   -- ^ Current bytecode
    } deriving (Eq, Show)

-- | Runtime errors
data ZAMError
    = InvalidOpcode Word8
    | StackUnderflow
    | HeapError String
    | TypeError String
    | InvalidAddress Addr
    | StepLimitExceeded
    | NotImplemented String
    deriving (Eq, Show)

-- | Result of execution
type Result a = Either ZAMError a

-- ============================================================================
-- Value Operations
-- ============================================================================

-- | Create an integer value
mkInt :: Int64 -> Value
mkInt n = Value (fromIntegral (n `shiftL` 1) .|. 1)

-- | Create a block pointer
mkBlock :: Addr -> Value
mkBlock (Addr a) = Value (a `shiftL` 1)

-- | Check if value is an integer
isInt :: Value -> Bool
isInt (Value v) = (v .&. 1) == 1

-- | Check if value is a block pointer
isBlock :: Value -> Bool
isBlock = not . isInt

-- | Get integer value (unsafe - check isInt first)
getInt :: Value -> Int64
getInt (Value v) = fromIntegral (v `shiftR` 1)

-- ============================================================================
-- Pretty Printing
-- ============================================================================

-- | Pretty print a value
ppValue :: Value -> String
ppValue v
    | isInt v   = show (getInt v)
    | otherwise = printf "Block@0x%x" (unValue v `shiftR` 1)

-- | Pretty print an error
ppError :: ZAMError -> String
ppError (InvalidOpcode op) = printf "Invalid opcode: %d (0x%02x)" op op
ppError StackUnderflow     = "Stack underflow"
ppError (HeapError msg)    = "Heap error: " ++ msg
ppError (TypeError msg)    = "Type error: " ++ msg
ppError (InvalidAddress (Addr a)) = printf "Invalid address: 0x%x" a
ppError StepLimitExceeded  = "Step limit exceeded"
ppError (NotImplemented op) = "Not implemented: " ++ op
