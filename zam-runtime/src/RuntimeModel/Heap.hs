{-# LANGUAGE RecordWildCards #-}

module RuntimeModel.Heap (
    -- * Heap type
    Heap(..),
    
    -- * Creation
    emptyHeap,
    
    -- * Allocation
    heapAlloc,
    heapAllocSmall,
    
    -- * Lookup
    heapLookup,
    heapLookupField,
    
    -- * Mutation
    heapStore,
    heapStoreField,
    
    -- * Closure operations
    makeClosure,
    decodeClosure,
    heapStoreClosureEnv,
    
    -- * Stats
    heapSize,
    heapBlocks
) where

import Data.IntMap (IntMap)
import qualified Data.IntMap as IntMap
import Data.Map (Map)
import qualified Data.Map as Map
import Data.Bits (shiftL, shiftR, (.|.))
import RuntimeModel.Values (Value(..), valLong, Header(..), Color(..), Tag, Block(..), closureTag, closureWosize, Addr(..), CodeAddr)

-- | Simplified heap model
-- In the C runtime, this would include:
-- - Young generation (nursery) for minor GC
-- - Old generation for major GC
-- - Page table for address classification
--
-- For initial modeling, we use a simple infinite heap
data Heap = Heap {
    hNextAddr :: Addr,                    -- ^ Next allocation address
    hBlocks   :: IntMap Block,            -- ^ Block storage
    hPageTable :: Map Int PageStatus,     -- ^ Page table (simplified)
    hStats    :: HeapStats                -- ^ Allocation statistics
} deriving (Show, Eq)

data PageStatus = NotInHeap | InHeap | InYoung
    deriving (Eq, Show, Ord)

data HeapStats = HeapStats {
    hsAllocations :: Int,
    hsTotalWords  :: Int
} deriving (Show, Eq)

-- | Empty heap starting at address 1024 (reserve low addresses)
emptyHeap :: Heap
emptyHeap = Heap {
    hNextAddr = Addr 1024,
    hBlocks = IntMap.empty,
    hPageTable = Map.empty,
    hStats = HeapStats 0 0
}

-- | Allocate a block on the heap
-- Returns (address of new block, updated heap)
heapAlloc :: Heap -> Int -> Tag -> [Value] -> (Addr, Heap)
heapAlloc heap@Heap{..} size tag fields = 
    let addr = hNextAddr
        header = Header size Black tag
        block = Block header fields
        newAddr = Addr (unAddr addr + size + 1)  -- +1 for header word
        newHeap = heap {
            hNextAddr = newAddr,
            hBlocks = IntMap.insert (unAddr addr) block hBlocks,
            hStats = HeapStats {
                hsAllocations = hsAllocations hStats + 1,
                hsTotalWords = hsTotalWords hStats + size + 1
            }
        }
    in (addr, newHeap)

-- | Allocate a small block (young generation simulation)
-- This is what Alloc_small macro does in C
heapAllocSmall :: Heap -> Int -> Tag -> (Addr, Heap)
heapAllocSmall h size tag = 
    let addr = hNextAddr h
        header = Header size Black tag
        block = Block header (replicate size (valLong 0))
        newAddr = Addr (unAddr addr + size + 1)
        newHeap = h {
            hNextAddr = newAddr,
            hBlocks = IntMap.insert (unAddr addr) block (hBlocks h)
        }
    in (addr, newHeap)

-- | Look up a block by address
heapLookup :: Heap -> Addr -> Maybe Block
heapLookup Heap{..} (Addr a) = IntMap.lookup a hBlocks

-- | Look up a specific field of a block
heapLookupField :: Heap -> Addr -> Int -> Maybe Value
heapLookupField heap addr idx = do
    Block _ fields <- heapLookup heap addr
    if idx >= 0 && idx < length fields
    then Just (fields !! idx)
    else Nothing

-- | Store a new block at address (used for updates)
heapStore :: Heap -> Addr -> Block -> Heap
heapStore heap@Heap{..} (Addr a) block = 
    heap { hBlocks = IntMap.insert a block hBlocks }

-- | Update a specific field of a block
heapStoreField :: Heap -> Addr -> Int -> Value -> Heap
heapStoreField heap@Heap{..} (Addr a) idx val =
    case IntMap.lookup a hBlocks of
        Just (Block hdr fields) ->
            let newFields = take idx fields ++ [val] ++ drop (idx + 1) fields
            in heap { hBlocks = IntMap.insert a (Block hdr newFields) hBlocks }
        Nothing -> heap  -- Silently ignore invalid stores (or could error)

-- | Create a closure (code pointer + environment)
-- The code address is stored as an untagged integer (multiplied by 2 + 1 to look like a small int)
makeClosure :: Heap -> CodeAddr -> [Value] -> (Value, Heap)
makeClosure heap codeAddr env = 
    let envSize = length env
        totalSize = 1 + envSize  -- code pointer + environment
        -- Store codeAddr as a tagged integer: (codeAddr << 1) | 1
        -- This ensures it looks like an integer and decodes correctly
        codeVal = Value (fromIntegral (codeAddr `shiftL` 1) .|. 1)
        (addr, heap') = heapAlloc heap totalSize closureTag (codeVal : env)
    in (Value (fromIntegral (unAddr addr) * 2), heap')  -- Block pointer

-- | Update a closure's environment (for recursive let bindings)
-- The closure block is [codeAddr, oldEnv...], we replace it with [codeAddr, newEnv...]
heapStoreClosureEnv :: Heap -> Addr -> [Value] -> Heap
heapStoreClosureEnv heap@Heap{..} (Addr a) newEnv =
    case IntMap.lookup a hBlocks of
        Just (Block hdr fields) ->
            case fields of
                (codePtr:_) ->
                    let newFields = codePtr : newEnv  -- Keep code pointer, replace env
                        newSize = length newFields
                        newHdr = hdr { hWosize = newSize }
                    in heap { hBlocks = IntMap.insert a (Block newHdr newFields) hBlocks }
                [] -> heap
        _ -> heap  -- Silently ignore invalid stores

-- | Decode a closure from a block
-- Returns (code address, environment)
-- The code address is stored as a tagged integer: (codeAddr << 1) | 1
decodeClosure :: Block -> (CodeAddr, [Value])
decodeClosure (Block _ fields) = 
    case fields of
        (codeVal:env) -> (fromIntegral (unValue codeVal `shiftR` 1), env)
        [] -> error "Empty closure block"

-- | Get total heap size in words
heapSize :: Heap -> Int
heapSize = hsTotalWords . hStats

-- | Get number of allocated blocks
heapBlocks :: Heap -> Int
heapBlocks = hsAllocations . hStats
