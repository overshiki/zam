{-# LANGUAGE RecordWildCards #-}

module RuntimeModel.Heap (
    -- * Heap type
    Heap(..),
    HeapStats(..),
    PageStatus(..),
    FreeBlock(..),
    FreeList(..),

    -- * Caml Light heap parameters
    minorHeapDefault,
    minorHeapMin,
    minorHeapMax,
    maxYoungWosize,
    pageWords,
    heapChunkPages,
    heapChunkMinPages,
    heapChunkWords,

    -- * Creation
    emptyHeap,

    -- * Generations and pointer classification
    pageIndexOf,
    pageStatus,
    isYoung,
    isInHeap,

    -- * Free list
    emptyFreeList,
    freeListBlocks,
    freeListWords,
    freeListAllocate,
    freeListInsert,
    heapFreeBlock,

    -- * Allocation
    heapAlloc,
    heapAllocSmall,
    youngRoom,
    heapAllocDouble,
    heapGetDouble,

    -- * Minor collection (minor_gc.c)
    oldify,
    oldifyMany,
    oldifyRefTable,
    resetNursery,
    minorCollection,

    -- * Major collection (major_gc.c)
    GCPhase(..),
    percentFree,
    sliceMargin,
    oldHeapWords,
    darken,
    startCycle,
    markSlice,
    sweepSlice,
    majorCollectionSlice,
    finishMajorCycle,
    heapModify,
    heapInitialize,
    heapModifyClosureEnv,

    -- * Lookup
    heapLookup,
    heapLookupField,

    -- * Mutation
    heapStore,
    heapStoreField,
    heapRemember,

    -- * Closure operations
    makeClosure,
    decodeClosure,
    heapStoreClosureEnv,

    -- * Stats
    heapSize,
    heapBlocks,
    heapFreeWords,
    heapYoungUsed
) where

import Data.IntMap (IntMap)
import qualified Data.IntMap as IntMap
import Data.List (foldl', mapAccumL)
import Data.Map (Map)
import qualified Data.Map as Map
import Data.Bits (shiftL, shiftR, (.|.))
import RuntimeModel.Values (Value(..), isInt, isBlock, Header(..), Color(..), Tag, Block(..), closureTag, floatTag, doubleWosize, doubleToBits, bitsToDouble, Addr(..), CodeAddr, addrValue, blockAddr, noScanTag)

-- ============================================================================
-- Caml Light heap parameters
-- ============================================================================

-- | The heap follows the Caml Light memory model (config.h, memory.h,
-- major_gc.h, freelist.c): a contiguous bump-allocated nursery in front of an
-- old generation of 4 KiB pages, with a coalescing free list.
--
-- Addresses are word indices of 64-bit words (a block's 'Addr' is the address
-- of its header word and the block occupies @wosize + 1@ words).

-- | Size of the nursery in words (@Minor_heap_def@ in config.h).
minorHeapDefault :: Int
minorHeapDefault = 32768

-- | Smallest nursery (@Minor_heap_min@).
minorHeapMin :: Int
minorHeapMin = 4096

-- | Largest nursery (@Minor_heap_max@).
minorHeapMax :: Int
minorHeapMax = 1 `shiftL` 28

-- | Largest block that may be allocated in the nursery (@Max_young_wosize@).
-- Anything bigger goes straight to the old generation.
maxYoungWosize :: Int
maxYoungWosize = 256

-- | Words in one page: @Page_size@ (4096 bytes) of 64-bit words.  In C the
-- page table is indexed by @(byte address) >> Page_log@; with word addresses
-- that is @addr `div` pageWords@.
pageWords :: Int
pageWords = 4096 `div` 8

-- | Pages in a freshly grown chunk, as for a default-size chunk
-- (@Heap_chunk_def@) and the minimum (@Heap_chunk_min@).
heapChunkPages, heapChunkMinPages :: Int
heapChunkPages = 62
heapChunkMinPages = 2

-- | Words in a default-size chunk of the old generation.
heapChunkWords :: Int
heapChunkWords = heapChunkPages * pageWords

-- | First word of the nursery (low addresses stay reserved) and first word of
-- the old generation.  The old base is page aligned and lies beyond the
-- nursery, so the two regions never overlap.
youngBase, oldBase :: Addr
youngBase = Addr 1024
oldBase = Addr (1 `shiftL` 20)

-- ============================================================================
-- Heap
-- ============================================================================

data Heap = Heap {
    hYoungStart :: Addr,                  -- ^ First word of the nursery
    hYoungPtr   :: Addr,                  -- ^ Bump pointer: next free nursery word
    hYoungEnd   :: Addr,                  -- ^ One past the last nursery word
    hOldNext    :: Addr,                  -- ^ Start of the next old-generation chunk
    hFreeList   :: FreeList,              -- ^ Coalescing free list of the old generation
    hPageTable  :: Map Int PageStatus,    -- ^ Page status, keyed by page index
    hBlocks     :: IntMap Block,          -- ^ Block storage, keyed by header address
    hRefTable   :: [(Addr, Int)],         -- ^ Remembered set: old blocks' fields that hold young values
    hGcPhase    :: GCPhase,               -- ^ Current phase of the major cycle (@gc_phase@)
    hGrayVals   :: [Value],               -- ^ Gray worklist (@gray_vals@), newest at the head
    hGrayCount  :: Int,                   -- ^ Number of entries on 'hGrayVals'
    hGrayLimit  :: Int,                   -- ^ Capacity of the worklist before @realloc_gray_vals@
    hMarkHp     :: Maybe Addr,            -- ^ Heap-rescan cursor while marking (@markhp@)
    hSweepHp    :: Maybe Addr,            -- ^ Sweep cursor (@gc_sweep_hp@); 'Nothing' outside a sweep
    hHeapIsPure :: Bool,                  -- ^ @heap_is_pure@: no gray block below 'hMarkHp'
    hAllocatedWords :: Int,               -- ^ Words allocated since the last major slice (@allocated_words@)
    hExtraHeapMemory :: Int,              -- ^ @extra_heap_memory@ (no finalisers: always 0 here)
    hStats      :: HeapStats              -- ^ Allocation statistics
} deriving (Show, Eq)

-- | What the page table says about a page (gc.h: @Not_in_heap@, @In_heap@,
-- @In_young@).
data PageStatus = NotInHeap | InHeap | InYoung
    deriving (Eq, Show, Ord)

-- | Phase of the major collector (@gc_phase@ in gc.h).  Caml Light runs one
-- endless mark -> sweep -> mark cycle, never a one-shot stop-the-world pass.
data GCPhase = PhaseMark | PhaseSweep
    deriving (Eq, Show)

-- | @Percent_free_def@ in config.h: the share of the old heap the collector
-- keeps free, which sets how much marking work each slice does.
percentFree :: Int
percentFree = 30

-- | @Margin@ in config.h: words of extra work every slice does.
sliceMargin :: Int
sliceMargin = 100

-- | @stat_heap_size / 128@: the size above which the gray worklist stops
-- growing and the collector falls back to rescanning the heap.
grayValsDivisor :: Int
grayValsDivisor = 128

data HeapStats = HeapStats {
    hsAllocations      :: Int,   -- ^ Blocks allocated so far, both generations
    hsTotalWords       :: Int,   -- ^ Words handed out so far, header word included
    hsYoungAllocs      :: Int,   -- ^ Blocks allocated in the nursery (@Alloc_small@)
    hsOldAllocs        :: Int,   -- ^ Blocks allocated in the old generation (@alloc_shr@)
    hsChunkWords       :: Int,   -- ^ Words obtained for the old generation
    hsMinorCollections :: Int,   -- ^ Minor collections run so far
    hsPromotedWords    :: Int,   -- ^ Words copied out of the nursery by promotion
    hsMajorCollections :: Int,   -- ^ Completed major cycles (mark and sweep)
    hsMajorWords       :: Int    -- ^ Words of marking and sweeping work done
} deriving (Show, Eq)

-- | A fresh heap: a nursery of @minorHeapDefault@ words whose pages are marked
-- 'InYoung', and an empty old generation with no chunks yet.
emptyHeap :: Heap
emptyHeap = Heap {
    hYoungStart = youngBase,
    hYoungPtr = youngBase,
    hYoungEnd = Addr (unAddr youngBase + minorHeapDefault),
    hOldNext = oldBase,
    hFreeList = emptyFreeList,
    hPageTable = Map.fromList [ (p, InYoung) | p <- nurseryPages ],
    hBlocks = IntMap.empty,
    hRefTable = [],
    hGcPhase = PhaseMark,
    hGrayVals = [],
    hGrayCount = 0,
    hGrayLimit = 2048,
    hMarkHp = Nothing,
    hSweepHp = Nothing,
    hHeapIsPure = True,
    hAllocatedWords = 0,
    hExtraHeapMemory = 0,
    hStats = HeapStats 0 0 0 0 0 0 0 0 0
}
  where
    nurseryPages =
        [ pageIndexOf youngBase
        .. pageIndexOf (Addr (unAddr youngBase + minorHeapDefault - 1)) ]

-- ============================================================================
-- Generations and pointer classification
-- ============================================================================

-- | The page an address belongs to.
pageIndexOf :: Addr -> Int
pageIndexOf (Addr a) = a `div` pageWords

-- | Status of the page an address belongs to.
pageStatus :: Heap -> Addr -> PageStatus
pageStatus Heap{..} a = Map.findWithDefault NotInHeap (pageIndexOf a) hPageTable

-- | Is the address inside the young generation?  Caml Light's @Is_young@: a
-- range check against the nursery, with no page table involved.
isYoung :: Heap -> Addr -> Bool
isYoung Heap{..} (Addr a) = a >= unAddr hYoungStart && a < unAddr hYoungEnd

-- | Is the address inside the old generation?  Caml Light's @Is_in_heap@: a
-- page table lookup.  Young blocks answer 'False' here (use 'isYoung' for
-- them) and so do addresses outside every chunk.  The write barrier and the
-- sweep depend on exactly this distinction.
isInHeap :: Heap -> Addr -> Bool
isInHeap h a = pageStatus h a == InHeap

-- ============================================================================
-- Coalescing free list (freelist.c)
-- ============================================================================

-- | One free block of the old generation, in the shape of a free-list entry:
-- the block's address and its wosize (@Wosize_bp@, header word not counted).
-- A free block of wosize @w@ occupies the @w + 1@ words starting at 'fbAddr'.
data FreeBlock = FreeBlock {
    fbAddr   :: Addr,
    fbWosize :: Int
} deriving (Eq, Show, Ord)

-- | The free list, kept sorted by address so that adjacent free blocks can be
-- merged (@fl_merge_block@).
newtype FreeList = FreeList [FreeBlock]
    deriving (Eq, Show)

emptyFreeList :: FreeList
emptyFreeList = FreeList []

-- | The free blocks, in address order.
freeListBlocks :: FreeList -> [FreeBlock]
freeListBlocks (FreeList bs) = bs

-- | Words on the free list, header words included.
freeListWords :: FreeList -> Int
freeListWords (FreeList bs) = sum [ fbWosize b + 1 | b <- bs ]

-- | First fit: take the lowest-address free block that fits @request@ words,
-- splitting it when it is larger (@fl_allocate@).  Returns the address of the
-- block to use and the free list without it.
freeListAllocate :: Int -> FreeList -> Maybe (Addr, FreeList)
freeListAllocate request (FreeList bs) = go bs
  where
    go [] = Nothing
    go (b : rest)
        | fbWosize b < request = skip b rest
        | fbWosize b == request = Just (fbAddr b, FreeList rest)
        | otherwise =
            -- Split: the low words become the block, the tail stays free.
            let restBlock = FreeBlock (Addr (unAddr (fbAddr b) + request + 1))
                                       (fbWosize b - request - 1)
            in Just (fbAddr b, FreeList (restBlock : rest))

    skip b rest = case go rest of
        Nothing -> Nothing
        Just (addr, FreeList rest') -> Just (addr, FreeList (b : rest'))

-- | Add a free block and merge it with its neighbours when they are adjacent,
-- so that two neighbouring free blocks become a single larger one.
freeListInsert :: FreeBlock -> FreeList -> FreeList
freeListInsert fb (FreeList bs) = FreeList (coalesce (insertSorted fb bs))
  where
    insertSorted x [] = [x]
    insertSorted x (y : ys)
        | fbAddr x <= fbAddr y = x : y : ys
        | otherwise = y : insertSorted x ys

    coalesce (a : b : rest)
        | unAddr (fbAddr a) + fbWosize a + 1 == unAddr (fbAddr b) =
            coalesce (FreeBlock (fbAddr a) (fbWosize a + fbWosize b + 1) : rest)
    coalesce (b : rest) = b : coalesce rest
    coalesce [] = []

-- | Release a block of the old generation: drop its contents and put it back on
-- the free list, coalescing with its neighbours.  This is what the sweep does
-- to dead blocks in the major GC.  The wosize comes from the block's own
-- header, so the free list can never disagree with the block layout; an
-- unknown address is ignored.
heapFreeBlock :: Heap -> Addr -> Heap
heapFreeBlock heap@Heap{..} addr@(Addr a) =
    case IntMap.lookup a hBlocks of
        Just (Block hdr _) -> heap {
            hBlocks = IntMap.delete a hBlocks,
            hFreeList = freeListInsert (FreeBlock addr (hWosize hdr)) hFreeList
        }
        Nothing -> heap

-- ============================================================================
-- Allocation
-- ============================================================================

-- | Allocate a block in the old generation, @alloc_shr@ in memory.c: the free
-- list is searched first, and when no free block fits, a new chunk of pages is
-- obtained and added to the free list.  The signature is unchanged from the
-- single-arena heap, so existing callers keep working.
--
-- As in @alloc_shr@, the new block is coloured Black when the collector is
-- marking or the address is above the sweep cursor, and White otherwise, so a
-- block created during a sweep is not freed by that sweep.  The words count
-- towards @allocated_words@, which paces the major slices.
heapAlloc :: Heap -> Int -> Tag -> [Value] -> (Addr, Heap)
heapAlloc heap size tag fields =
    let (addr, heap1) = allocShr heap size
        block = Block (Header size (allocColor heap1 addr) tag) fields
        stats = hStats heap1
        heap2 = heap1 {
            hBlocks = IntMap.insert (unAddr addr) block (hBlocks heap1),
            hAllocatedWords = hAllocatedWords heap1 + size + 1,
            hStats = stats {
                hsAllocations = hsAllocations stats + 1,
                hsTotalWords  = hsTotalWords stats + size + 1,
                hsOldAllocs   = hsOldAllocs stats + 1
            }
        }
    in (addr, heap2)

-- | Colour of a freshly allocated old-generation block:
-- @if (gc_phase == Phase_mark || hp >= gc_sweep_hp) Black else White@.
allocColor :: Heap -> Addr -> Color
allocColor Heap{..} addr
    | hGcPhase == PhaseMark = Black
    | otherwise = case hSweepHp of
        Just sweep | unAddr addr >= unAddr sweep -> Black
        _ -> White

-- | Reserve @size@ words of the old generation.  Returns the header address of
-- a region of @size + 1@ mutually unused words.
allocShr :: Heap -> Int -> (Addr, Heap)
allocShr heap0 size =
    case freeListAllocate size (hFreeList heap0) of
        Just (addr, fl) -> (addr, heap0 { hFreeList = fl })
        Nothing ->
            let heap1 = expandHeap heap0 size
            in case freeListAllocate size (hFreeList heap1) of
                Just (addr, fl) -> (addr, heap1 { hFreeList = fl })
                Nothing -> error "allocShr: a fresh chunk did not yield the block"

-- | Obtain a new chunk of the old generation, mark its pages 'InHeap' and put
-- the whole chunk on the free list as one free block (@expand_heap@ +
-- @fl_add_block@).  The chunk is at least @heapChunkPages@ pages and large
-- enough for the requested block.
expandHeap :: Heap -> Int -> Heap
expandHeap heap@Heap{..} size
    | chunkPages < heapChunkMinPages = error "expandHeap: chunk below Heap_chunk_min"
    | otherwise = heap {
        hOldNext = Addr (unAddr start + chunkWords),
        hFreeList = freeListInsert chunkBlock hFreeList,
        hPageTable = foldl' (\m p -> Map.insert p InHeap m) hPageTable chunkPageIds,
        hStats = (hStats) {
            hsChunkWords = hsChunkWords (hStats) + chunkWords
        }
    }
  where
    chunkPages = max heapChunkPages (pagesFor (size + 1))
    chunkWords = chunkPages * pageWords
    start = hOldNext
    pagesFor words_ = (words_ + pageWords - 1) `div` pageWords
    firstPage = pageIndexOf start
    chunkPageIds = [ firstPage .. firstPage + chunkPages - 1 ]
    chunkBlock = FreeBlock start (chunkWords - 1)  -- one header word of its own

-- | Is there room for a block of @size@ words at the nursery bump pointer?
-- The caller runs a minor collection when this is 'False'
-- (@Alloc_small@: @young_ptr += Bhsize_wosize(wosize);
-- if (young_ptr > young_end) minor_collection();@).
youngRoom :: Heap -> Int -> Bool
youngRoom Heap{..} size = unAddr hYoungPtr + size + 1 <= unAddr hYoungEnd

-- | Allocate a small block in the nursery, @Alloc_small@ in memory.h: the
-- bump pointer moves by @size + 1@ words.  Blocks larger than
-- @Max_young_wosize@, and blocks that do not fit in the remaining nursery,
-- go to the old generation instead; a caller that wants the nursery emptied
-- rather than bypassed checks 'youngRoom' and runs 'minorCollection' first.
heapAllocSmall :: Heap -> Int -> Tag -> [Value] -> (Addr, Heap)
heapAllocSmall heap@Heap{..} size tag fields
    | size > maxYoungWosize = heapAlloc heap size tag fields
    | youngRoom heap size = let addr = hYoungPtr
                                block = Block (Header size Black tag) fields
                                stats = hStats
                                heap' = heap {
                                    hYoungPtr = Addr (unAddr addr + size + 1),
                                    hBlocks = IntMap.insert (unAddr addr) block hBlocks,
                                    hStats = stats {
                                        hsAllocations = hsAllocations stats + 1,
                                        hsTotalWords  = hsTotalWords stats + size + 1,
                                        hsYoungAllocs = hsYoungAllocs stats + 1
                                    }
                                }
                            in (addr, heap')
    | otherwise =
        -- The nursery is full and the caller did not collect: put the block
        -- in the old generation so that nothing is lost.
        heapAlloc heap size tag fields

-- | Box a double the way Caml Light does (@copy_double@ in mlvalues.h):
-- @Alloc_small(res, Double_wosize, Double_tag); Store_double_val(res, d)@.
-- The caller picks the allocation path (the interpreter's 'allocFloat' goes
-- through the nursery); this is the old-generation step.
heapAllocDouble :: Heap -> Double -> (Heap, Value)
heapAllocDouble heap d =
    let (addr, heap') = heapAlloc heap doubleWosize floatTag [doubleToBits d]
    in (heap', addrValue addr)

-- | Read a boxed double back out of the heap.  Nothing when the value is not a
-- pointer to a 'floatTag' block (in particular, never for an integer).
heapGetDouble :: Heap -> Value -> Maybe Double
heapGetDouble heap v
    | isBlock v = case heapLookup heap (blockAddr v) of
        Just block
            | hTag (bHeader block) == floatTag -> case bFields block of
                (w:_) -> Just (bitsToDouble w)
                _     -> Nothing
        _ -> Nothing
    | otherwise = Nothing

-- ============================================================================
-- Minor collection (minor_gc.c)
-- ============================================================================

-- | Promote one value out of the nursery: @oldify@ in minor_gc.c.
--
-- Immediates and values that are not in the nursery come back unchanged.  A
-- young block is copied into the old generation with 'heapAlloc' (@alloc_shr@);
-- the young copy is left behind with a 'Blue' header and the new address in
-- field 0, so that a second reference to the same block finds the copy.  The
-- fields of a block with @tag < No_scan_tag@ are then promoted too; a block at
-- or above 'noScanTag' is copied verbatim, unscanned.  Returns the promoted
-- value and the heap with both copies in place.
oldify :: Heap -> Value -> (Value, Heap)
oldify heap v
    | isInt v = (v, heap)
    | not (isYoung heap addr) = (v, heap)
    | otherwise =
        case heapLookup heap addr of
            Nothing -> (v, heap)
            Just (Block hdr fields)
              | hColor hdr == Blue ->
                  -- Already promoted: field 0 holds the forwarding pointer.
                  case fields of
                      (forward : _) -> (forward, heap)
                      [] -> (v, heap)
              | hTag hdr >= noScanTag ->
                  -- Unscanned block: copy the fields verbatim.
                  let (newAddr, heap1) = heapAlloc heap (hWosize hdr) (hTag hdr) fields
                      heap2 = markForward heap1 addr hdr newAddr
                  in (addrValue newAddr, heap2)
              | otherwise ->
                  -- Scanned block: copy first, mark the copy as a forward, then
                  -- promote the fields of the *old* copy in place (the C
                  -- version recurses on the young block's fields, writes them
                  -- into the copy and updates the young fields themselves).
                  let (newAddr, heap1) = heapAlloc heap (hWosize hdr) (hTag hdr) fields
                      heap2 = markForward heap1 addr hdr newAddr
                      (heap3, fields') = oldifyMany heap2 fields
                      heap4 = case heapLookup heap3 newAddr of
                                  Just (Block newHdr _) ->
                                      heapStore heap3 newAddr (Block newHdr fields')
                                  Nothing -> heap3
                      promoted = hWosize hdr + 1
                      stats = hStats heap4
                      heap5 = heap4 {
                          hStats = stats {
                              hsPromotedWords = hsPromotedWords stats + promoted
                          }
                      }
                  in (addrValue newAddr, heap5)
  where
    addr = blockAddr v

-- | Promote a list of values, left to right.
oldifyMany :: Heap -> [Value] -> (Heap, [Value])
oldifyMany heap0 values = mapAccumL step heap0 values
  where
    step heap v = let (v', heap') = oldify heap v in (heap', v')

-- | Replace a promoted young block by its forwarding record: header 'Blue',
-- the new address in field 0 (@Bluehd_hd(Hd_val(v)); Field(v, 0) = result@).
-- The block is dead as soon as the nursery is reset; it exists only so that
-- later references to the same block find the copy.
markForward :: Heap -> Addr -> Header -> Addr -> Heap
markForward heap addr hdr newAddr =
    heapStore heap addr (Block (Header 1 Blue (hTag hdr)) [addrValue newAddr])

-- | Re-scan the remembered set, then empty it: every field recorded in the ref
-- table belongs to an old-generation block but may hold a pointer into the
-- nursery, so its current value is promoted and written back
-- (@for (r = ref_table; r < ref_table_ptr; r++) oldify(*r, **r); ref_table_ptr
-- = ref_table@).
--
-- In C an entry is a @value *@ pointing at the field.  Addresses here are word
-- indices rather than machine addresses and a block's fields live in its
-- 'Block' record, so an entry is the pair (block address, field index); the
-- write barrier that fills the table is 'RuntimeModel.Interpreter.storeField'.
oldifyRefTable :: Heap -> Heap
oldifyRefTable heap0 = foldl' step (heap0 { hRefTable = [] }) entries
  where
    entries = hRefTable heap0
    step heap (addr, idx) =
        case heapLookupField heap addr idx of
            Just v
              | isBlock v && isYoung heap (blockAddr v) ->
                  let (v', heap') = oldify heap v
                  in heapStoreField heap' addr idx v'
            _ -> heap

-- | Empty the nursery: restart the bump pointer at the beginning of the young
-- generation and drop every block that lived there (the promoted copies are in
-- the old generation, the forwarding records are dead).  @young_ptr =
-- young_start@ in minor_gc.c.
resetNursery :: Heap -> Heap
resetNursery heap@Heap{..} =
    let lo = unAddr hYoungStart
        hi = unAddr hYoungPtr
        -- Kept blocks: everything below the nursery (unused) and everything at
        -- or above the bump pointer (the old generation).
        (_, fromStart) = IntMap.split (lo - 1) hBlocks
        -- Blocks at or above the bump pointer are the old generation; those in
        -- between lived in the nursery and are dropped with it.
        (_, old) = IntMap.split (hi - 1) fromStart
        stats = hStats
        heap' = heap {
            hYoungPtr = hYoungStart,
            hBlocks = old,
            hStats = stats {
                hsMinorCollections = hsMinorCollections stats + 1
            }
        }
    in heap'

-- | A minor collection (@minor_collection@ in minor_gc.c): promote every root,
-- re-scan the remembered set, then restart the nursery.  Returns the promoted
-- roots, which now point into the old generation.
--
-- The roots of a ZAM run are not a flat list (accumulator, argument stack,
-- return-stack frames, environment, globals), so the interpreter weaves
-- 'oldifyMany', 'oldifyRefTable' and 'resetNursery' over its own state
-- instead of calling this directly; it is the same sequence.
minorCollection :: Heap -> [Value] -> (Heap, [Value])
minorCollection heap roots =
    let (heap1, roots') = oldifyMany heap roots
        heap2 = oldifyRefTable heap1
    in (resetNursery heap2, roots')

-- ============================================================================
-- Major collection (major_gc.c)
-- ============================================================================

-- | Words of the old generation obtained so far (@stat_heap_size@ in C).
oldHeapWords :: Heap -> Int
oldHeapWords = hsChunkWords . hStats

-- | @darken@: if the value is a block in the old generation whose header is
-- White, turn it Gray and put it on the worklist.  Immediates, young blocks,
-- blocks outside the heap and blocks of any other colour are left alone.
--
-- The worklist grows until it reaches @stat_heap_size / 128@; beyond that the
-- oldest half is dropped and the heap is rescanned instead
-- (@realloc_gray_vals@), which clears @heap_is_pure@.
darken :: Heap -> Value -> Heap
darken heap v
    | isBlock v
    , let addr = blockAddr v
    , isInHeap heap addr
    , Just (Block hdr fields) <- heapLookup heap addr
    , hColor hdr == White =
        let heap1 = heapStore heap addr (Block (hdr { hColor = Gray }) fields)
            count = hGrayCount heap1 + 1
            heap2 = heap1 { hGrayVals = v : hGrayVals heap1
                          , hGrayCount = count }
        in if count >= hGrayLimit heap1 then reallocGrayVals heap2 else heap2
    | otherwise = heap

-- | @realloc_gray_vals@: double the worklist while it has not reached
-- @stat_heap_size / 128@; after that, drop the oldest half and mark the heap
-- impure so the collector rescans it for the dropped gray blocks.
reallocGrayVals :: Heap -> Heap
reallocGrayVals heap@Heap{..}
    | hGrayLimit < oldHeapWords heap `div` grayValsDivisor =
        heap { hGrayLimit = hGrayLimit * 2 }
    | otherwise =
        let keep = min (hGrayLimit `div` 2) hGrayCount
        in heap { hGrayVals = take keep hGrayVals
                , hGrayCount = keep
                , hHeapIsPure = False }

-- | @start_cycle@: darken the roots and begin marking.  Called when a sweep
-- completes, so the collector is one endless mark -> sweep -> mark cycle.
startCycle :: Heap -> [Value] -> Heap
startCycle heap roots =
    (foldl' darken heap roots) {
        hGcPhase = PhaseMark,
        hMarkHp = Nothing,
        hSweepHp = Nothing
    }

-- | The old-generation block whose header is at or after @from@.
nextOldBlock :: Heap -> Addr -> Maybe (Int, Block)
nextOldBlock heap@Heap{..} (Addr from) = skip (IntMap.lookupGE from hBlocks)
  where
    skip Nothing = Nothing
    skip (Just (a, blk))
        | not (isInHeap heap (Addr a)) = skip (IntMap.lookupGE (a + 1) hBlocks)
        | otherwise = Just (a, blk)

-- | @mark_slice@: do up to @work@ words of marking.  A gray value popped from
-- the worklist is turned Black and, when its tag is below 'noScanTag', its
-- fields are darkened.  When the worklist is empty the old heap is rescanned
-- from 'hMarkHp' for gray blocks; when that is exhausted too the collector
-- moves on to the sweep phase.
markSlice :: Int -> Heap -> [Value] -> Heap
markSlice work0 heap0 _roots = go work0 heap0
  where
    go work heap
      | work <= 0 = heap
      | hGcPhase heap /= PhaseMark = heap
      | otherwise = case hGrayVals heap of
          (v : rest) ->
              let heap1 = heap { hGrayVals = rest
                               , hGrayCount = hGrayCount heap - 1 }
              in case heapLookup heap1 (blockAddr v) of
                  Just (Block hdr fields)
                    | isInHeap heap1 (blockAddr v) ->
                        let heap2 = heapStore heap1 (blockAddr v)
                                          (Block (hdr { hColor = Black }) fields)
                            heap3 = if hTag hdr < noScanTag
                                       then foldl' darken heap2 fields
                                       else heap2
                        in go (work - (hWosize hdr + 1)) heap3
                  _ -> go work heap1
          [] -> case hMarkHp heap of
              Just cursor -> case nextOldBlock heap cursor of
                  Just (a, Block hdr _) ->
                      let heap1 = heap { hMarkHp = Just (Addr (a + hWosize hdr + 1)) }
                      in if hColor hdr == Gray
                           then
                               let heap2 = heap1 {
                                       hGrayVals = addrValue (Addr a) : hGrayVals heap1,
                                       hGrayCount = hGrayCount heap1 + 1
                                   }
                               in go work heap2
                           else go work heap1
                  Nothing -> go work heap { hMarkHp = Nothing }
              Nothing
                | not (hHeapIsPure heap) ->
                    go work heap { hHeapIsPure = True
                                 , hMarkHp = Just oldBase }
                | otherwise -> startSweep heap

-- | Switch from marking to sweeping (@gc_phase = Phase_sweep@,
-- @gc_sweep_hp = heap_start@).
startSweep :: Heap -> Heap
startSweep heap = heap {
    hGcPhase = PhaseSweep,
    hSweepHp = Just oldBase,
    hMarkHp = Nothing,
    hGrayVals = [],
    hGrayCount = 0
}

-- | @sweep_slice@: do up to @work@ words of sweeping over the old generation.
-- A White block goes back to the free list (a Blue block in C), a Black block
-- is turned White again; when the heap is exhausted the cycle is complete and
-- the next one starts with 'startCycle'.
sweepSlice :: Int -> Heap -> [Value] -> Heap
sweepSlice work0 heap0 roots = go work0 heap0
  where
    go work heap
      | work <= 0 = heap
      | hGcPhase heap /= PhaseSweep = heap
      | otherwise = case hSweepHp heap of
          Nothing -> finishSweep heap
          Just cursor -> case nextOldBlock heap cursor of
              Just (a, Block hdr fields) ->
                  let work' = work - (hWosize hdr + 1)
                      heap1 = case hColor hdr of
                          White -> heapFreeBlock heap (Addr a)
                          -- Gray is an assertion failure in C; treat like Black.
                          _ -> heapStore heap (Addr a)
                                   (Block (hdr { hColor = White }) fields)
                      heap2 = heap1 { hSweepHp = Just (Addr (a + hWosize hdr + 1)) }
                  in go work' heap2
              Nothing -> finishSweep heap

    -- @chunk == NULL@ in C: the sweep is over, count the collection and start
    -- the next cycle.
    finishSweep heap =
        let stats = hStats heap
            heap1 = heap {
                hSweepHp = Nothing,
                hStats = stats { hsMajorCollections = hsMajorCollections stats + 1 }
            }
        in startCycle heap1 roots

-- | @major_collection_slice@: whatever work the words allocated since the last
-- slice justify.  Marking work is
-- @2 * (100 - percent_free) * (allocated_words * 3 / percent_free / 2) + Margin@
-- words, sweeping work @200 * (allocated_words * 3 / percent_free / 2) + Margin@.
majorCollectionSlice :: Heap -> [Value] -> Heap
majorCollectionSlice heap roots =
    let tick = hAllocatedWords heap * 3 `div` percentFree `div` 2
               + 100 * hExtraHeapMemory heap
        work = case hGcPhase heap of
            PhaseMark  -> 2 * (100 - percentFree) * tick + sliceMargin
            PhaseSweep -> 200 * tick + sliceMargin
        heap1 = case hGcPhase heap of
            PhaseMark  -> markSlice work heap roots
            PhaseSweep -> sweepSlice work heap roots
        stats = hStats heap1
    in heap1 {
        hAllocatedWords = 0,
        hExtraHeapMemory = 0,
        hStats = stats { hsMajorWords = hsMajorWords stats + hAllocatedWords heap }
    }

-- | @finish_major_cycle@: run marking and sweeping to the end of the cycle.
-- The nursery must be empty (a minor collection has just run).
finishMajorCycle :: Heap -> [Value] -> Heap
finishMajorCycle heap0 roots =
    let heap1 = case hGcPhase heap0 of
            PhaseMark  -> markSlice maxBound heap0 roots
            PhaseSweep -> heap0
        heap2 = case hGcPhase heap1 of
            PhaseSweep -> sweepSlice maxBound heap1 roots
            PhaseMark  -> heap1
    in heap2

-- ============================================================================
-- Lookup and mutation
-- ============================================================================

-- | Look up a block by address.
heapLookup :: Heap -> Addr -> Maybe Block
heapLookup Heap{..} (Addr a) = IntMap.lookup a hBlocks

-- | Look up a specific field of a block.
heapLookupField :: Heap -> Addr -> Int -> Maybe Value
heapLookupField heap addr idx = do
    Block _ fields <- heapLookup heap addr
    if idx >= 0 && idx < length fields
    then Just (fields !! idx)
    else Nothing

-- | Store a new block at address (used for updates).
heapStore :: Heap -> Addr -> Block -> Heap
heapStore heap@Heap{..} (Addr a) block =
    heap { hBlocks = IntMap.insert a block hBlocks }

-- | Update a specific field of a block.
heapStoreField :: Heap -> Addr -> Int -> Value -> Heap
heapStoreField heap@Heap{..} (Addr a) idx val =
    case IntMap.lookup a hBlocks of
        Just (Block hdr fields) ->
            let newFields = take idx fields ++ [val] ++ drop (idx + 1) fields
            in heap { hBlocks = IntMap.insert a (Block hdr newFields) hBlocks }
        Nothing -> heap  -- Silently ignore invalid stores (or could error)

-- | Record that the field at @idx@ of the old block at @addr@ holds a young
-- value: an entry in Caml Light's @ref_table@, which 'oldifyRefTable' re-scans
-- at the next minor collection.
heapRemember :: Heap -> Addr -> Int -> Heap
heapRemember heap addr idx
    | entry `elem` hRefTable heap = heap
    | otherwise = heap { hRefTable = entry : hRefTable heap }
  where
    entry = (addr, idx)

-- | @Modify@ in memory.h, the store barrier.  Store @val@ into field @idx@ of
-- the block at @addr@, and when the block is in the old generation:
--
--   * while the collector is marking, darken the value being overwritten, so
--     that the marking snapshot stays correct;
--   * if the new value is a young block and the old value was not, record the
--     field in the remembered set ('heapRemember') so the next minor
--     collection promotes it.
heapModify :: Heap -> Addr -> Int -> Value -> Heap
heapModify heap addr idx val
    | not (isInHeap heap addr) = heapStoreField heap addr idx val
    | otherwise = case heapLookupField heap addr idx of
        Nothing -> heapStoreField heap addr idx val
        Just old ->
            let heap1 = if hGcPhase heap == PhaseMark then darken heap old else heap
                store = heapStoreField heap1 addr idx val
            in if isBlock val && isYoung heap1 (blockAddr val)
                  && not (isBlock old && isYoung heap1 (blockAddr old))
                 then heapRemember store addr idx
                 else store

-- | @initialize@ in memory.h: store a value into a freshly allocated old
-- block.  There is no previous value to darken, so only the young-value half
-- of 'heapModify' applies.
heapInitialize :: Heap -> Addr -> Int -> Value -> Heap
heapInitialize heap addr idx val
    | isInHeap heap addr && isBlock val && isYoung heap (blockAddr val) =
        heapRemember (heapStoreField heap addr idx val) addr idx
    | otherwise = heapStoreField heap addr idx val

-- | Rewrite a closure's environment (a recursive @let@ patching in the
-- recursive environment) through the barriers: the code pointer in field 0 is
-- kept, the old environment is darkened while marking, and each new field goes
-- through 'heapInitialize'.
heapModifyClosureEnv :: Heap -> Addr -> [Value] -> Heap
heapModifyClosureEnv heap addr@(Addr a) newEnv =
    case heapLookup heap addr of
        Just (Block hdr (codePtr : oldEnv)) ->
            let heap0 = if hGcPhase heap == PhaseMark
                          then foldl' darken heap oldEnv
                          else heap
                heap1 = heapStore heap0 addr
                            (Block (hdr { hWosize = 1 + length newEnv })
                                   (codePtr : newEnv))
            in foldl' (\h (i, v) -> heapInitialize h addr i v) heap1 (zip [1 ..] newEnv)
        _ -> heap

-- ============================================================================
-- Closure operations
-- ============================================================================

-- | Create a closure (code pointer + environment).
-- The code address is stored as an untagged integer (multiplied by 2 + 1 to look like a small int)
makeClosure :: Heap -> CodeAddr -> [Value] -> (Value, Heap)
makeClosure heap codeAddr env =
    let envSize = length env
        totalSize = 1 + envSize  -- code pointer + environment
        -- Store codeAddr as a tagged integer: (codeAddr << 1) | 1
        -- This ensures that it looks like an integer and decodes correctly
        codeVal = Value (fromIntegral (codeAddr `shiftL` 1) .|. 1)
        (addr, heap') = heapAlloc heap totalSize closureTag (codeVal : env)
    in (Value (fromIntegral (unAddr addr) * 2), heap')  -- Block pointer

-- | Update a closure's environment (for recursive let bindings).
-- The closure block is [codeAddr, oldEnv...], we replace it with [codeAddr, newEnv...].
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

-- | Decode a closure from a block.
-- Returns (code address, environment).
-- The code address is stored as a tagged integer: (codeAddr << 1) | 1
decodeClosure :: Block -> (CodeAddr, [Value])
decodeClosure (Block _ fields) =
    case fields of
        (codeVal:env) -> (fromIntegral (unValue codeVal `shiftR` 1), env)
        [] -> error "Empty closure block"

-- ============================================================================
-- Stats
-- ============================================================================

-- | Get total heap size in words handed out so far.
heapSize :: Heap -> Int
heapSize = hsTotalWords . hStats

-- | Get number of allocated blocks.
heapBlocks :: Heap -> Int
heapBlocks = hsAllocations . hStats

-- | Words on the old generation's free list, header words included.
heapFreeWords :: Heap -> Int
heapFreeWords = freeListWords . hFreeList

-- | Words used in the nursery so far.
heapYoungUsed :: Heap -> Int
heapYoungUsed Heap{..} = unAddr hYoungPtr - unAddr hYoungStart
