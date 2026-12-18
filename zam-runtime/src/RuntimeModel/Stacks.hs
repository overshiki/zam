{-# LANGUAGE RecordWildCards #-}

module RuntimeModel.Stacks (
    -- * Generic stack
    Stack(..),
    StackError(..),
    emptyStack,
    stackPush,
    stackPop,
    stackPopN,
    stackPeek,
    stackPoke,
    stackSize,
    stackResize,
    stackToList,
    
    -- * Argument stack
    ArgStack,
    
    -- * Return stack frames
    ReturnFrame(..),
    TrapFrame(..),
    Frame(..),
    RetStack,
    
    -- * Frame operations
    pushReturnFrame,
    popReturnFrame,
    pushTrapFrame,
    popTrapFrame,
    
    -- * Constants
    defaultStackSize,
    markValue
) where

import Data.Sequence (Seq, (<|), (|>), (><))
import qualified Data.Sequence as Seq
import Data.Foldable (toList)
import RuntimeModel.Values (Value(..), valLong, markValue, CodeAddr)

-- | Stack errors
data StackError 
    = StackOverflow 
    | StackUnderflow 
    | InvalidOffset
    deriving (Eq, Show)

-- | Generic stack with downward growth (high to low addresses)
-- The stack pointer (sPtr) starts at sHigh and decreases on push
data Stack a = Stack {
    sLow      :: Int,           -- ^ Logical low bound
    sHigh     :: Int,           -- ^ Logical high bound (where stack starts)
    sContents :: Seq a,         -- ^ Actual contents (top is leftmost)
    sPtr      :: Int            -- ^ Current pointer (decreases as we push)
} deriving (Show, Eq)

-- | Create empty stack with given capacity
emptyStack :: Int -> Stack a
emptyStack capacity = Stack {
    sLow = 0,
    sHigh = capacity,
    sContents = Seq.empty,
    sPtr = capacity
}

-- | Number of elements on stack
stackSize :: Stack a -> Int
stackSize Stack{..} = sHigh - sPtr

-- | Convert stack to list (from top to bottom)
stackToList :: Stack a -> [a]
stackToList = toList . sContents

-- | Push to stack (grows downward)
stackPush :: a -> Stack a -> Either StackError (Stack a)
stackPush x s@Stack{..}
    | sPtr <= sLow = Left StackOverflow
    | otherwise = Right $ s {
        sContents = x <| sContents,
        sPtr = sPtr - 1
    }

-- | Pop from stack
stackPop :: Stack a -> Either StackError (a, Stack a)
stackPop s@Stack{..}
    | Seq.null sContents = Left StackUnderflow
    | otherwise = 
        let (x Seq.:< rest) = Seq.viewl sContents
        in Right (x, s {
            sContents = rest,
            sPtr = sPtr + 1
        })

-- | Pop N elements from stack (returns elements in reverse order of popping)
-- That is, stackPopN 3 [a,b,c,d] returns ([c,b,a], [d]) where c was top
stackPopN :: Int -> Stack a -> ([a], Stack a)
stackPopN n s@Stack{..}
    | n <= 0 = ([], s)
    | otherwise =
        let (popped, rest) = Seq.splitAt n sContents
            poppedList = toList popped
        in (poppedList, s {
            sContents = rest,
            sPtr = sPtr + n
        })

-- | Peek at offset from stack pointer
-- offset 0 = rsp[0] = top of stack
-- offset 1 = rsp[1] = second from top
stackPeek :: Int -> Stack a -> Either StackError a
stackPeek offset Stack{..}
    | offset < 0 = Left InvalidOffset
    | otherwise = 
        let idx = offset  -- 0-indexed from top of contents
        in case Seq.lookup idx sContents of
            Just x  -> Right x
            Nothing -> Left InvalidOffset

-- | Poke (write) at offset from stack pointer
stackPoke :: Int -> a -> Stack a -> Either StackError (Stack a)
stackPoke offset x s@Stack{..}
    | offset < 0 = Left InvalidOffset
    | otherwise = 
        let idx = offset
        in if idx < Seq.length sContents
           then Right $ s { sContents = Seq.update idx x sContents }
           else Left InvalidOffset

-- | Resize stack (doubles capacity)
-- This models the bug-prone operation in C runtime
stackResize :: Int -> Stack a -> Stack a
stackResize newCapacity s@Stack{..} = 
    let -- Shift amount: new_high - old_high
        shift = newCapacity - sHigh
        -- New pointer maintains same relative position
        newPtr = sPtr + shift
    in s {
        sHigh = newCapacity,
        sPtr = newPtr
        -- Contents stay the same (logical model)
    }

-- ============================================================================
-- Return Stack Frames
-- ============================================================================

-- | Return frame (saved state for function call)
data ReturnFrame = ReturnFrame {
    rfPc        :: CodeAddr,    -- ^ Return address
    rfEnv       :: [Value],     -- ^ Saved environment
    rfCacheSize :: Int          -- ^ Saved cache size
} deriving (Show, Eq)

-- | Trap frame (exception handler)
data TrapFrame = TrapFrame {
    tfPc        :: CodeAddr,    -- ^ Handler code address
    tfEnv       :: [Value],     -- ^ Saved environment
    tfCacheSize :: Int,         -- ^ Saved cache size (includes asp and tp)
    tfAsp       :: Int,         -- ^ Saved argument stack pointer
    tfTp        :: Int          -- ^ Link to previous trap frame
} deriving (Show, Eq)

-- | Frame type (return or trap)
data Frame 
    = FReturn ReturnFrame 
    | FTrap TrapFrame
    deriving (Show, Eq)

-- | Argument stack is just values
type ArgStack = Stack Value

-- | Return stack holds frames
type RetStack = Stack Frame

-- | Push a return frame
pushReturnFrame :: CodeAddr -> [Value] -> Int -> RetStack -> Either StackError RetStack
pushReturnFrame pc env cacheSize stack = 
    stackPush (FReturn $ ReturnFrame pc env cacheSize) stack

-- | Pop a return frame
popReturnFrame :: RetStack -> Either StackError (ReturnFrame, RetStack)
popReturnFrame stack = do
    (frame, stack') <- stackPop stack
    case frame of
        FReturn rf -> Right (rf, stack')
        FTrap _    -> error "Expected return frame, got trap frame"

-- | Push a trap frame
pushTrapFrame :: CodeAddr -> [Value] -> Int -> Int -> Int -> RetStack -> Either StackError RetStack
pushTrapFrame pc env cacheSize aspPtr tpIdx stack =
    -- Note: cacheSize for trap frame is actual_cache + 2 (for asp and tp)
    stackPush (FTrap $ TrapFrame pc env (cacheSize + 2) aspPtr tpIdx) stack

-- | Pop a trap frame
popTrapFrame :: RetStack -> Either StackError (TrapFrame, RetStack)
popTrapFrame stack = do
    (frame, stack') <- stackPop stack
    case frame of
        FTrap tf -> Right (tf, stack')
        FReturn _ -> error "Expected trap frame, got return frame"

-- | Default stack size (from C runtime: usually 512KB)
defaultStackSize :: Int
defaultStackSize = 512 * 1024 `div` 8  -- 64K words on 64-bit
