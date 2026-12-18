{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}

module RuntimeModel.Interpreter (
    -- * ZAM State
    ZAMState(..),
    initialState,
    
    -- * Execution monad
    ZAM,
    runZAM,
    runZAM',
    
    -- * Loading @.byt@ files
    loadBytecode,
    runBytecodeFile,
    
    -- * Errors
    ZAMError(..),
    
    -- * Trace events
    TraceEvent(..),
    
    -- * Core instructions
    step,
    execute,
    
    -- * Instruction implementations
    execConstByte,
    execConstShort,
    execAccess,
    execAcc0, execAcc1, execAcc2, execAcc3, execAcc4, execAcc5,
    execPush,
    execPushMark,
    execLet,
    execEndLet,
    execApply,
    execAppTerm,
    execReturn,
    execGrab,
    execClosure,
    execBranch,
    execBranchIf,
    execBranchIfNot,
    execGetGlobal,
    execSetGlobal,
    
    -- * Heap allocation and minor collection
    allocBlock,
    allocClosure,
    storeField,
    gcMinor,
    zamRoots,
    zamRootsList,
    
    -- * Helpers
    advancePC,
    readByte,
    readShort,
    traceEvent,
    getCacheValue,
    setCacheValue,
    checkAndResizeStacks,
    runUntilStop,
    getResult,
    
    -- * Configuration
    Config(..),
    defaultConfig
) where

import Control.Monad.State
import Control.Monad.Except
import Control.Monad (when, unless)
import qualified Data.ByteString as BS
import qualified RuntimeModel.Bytecode as BC
import Data.Word (Word8, Word16)
import Data.Bits (shiftL, shiftR, (.|.))
import Data.Int (Int16)
import Data.Traversable (mapAccumL)

import RuntimeModel.Values hiding (decodeFloatVal, encodeFloatVal)
import qualified RuntimeModel.Values as V
import RuntimeModel.Stacks
import RuntimeModel.Heap

-- ============================================================================
-- Configuration
-- ============================================================================

data Config = Config {
    cfgMaxSteps      :: Int,      -- ^ Maximum execution steps
    cfgStackSize     :: Int,      -- ^ Initial stack size
    cfgTraceEnabled  :: Bool,     -- ^ Enable trace output
    cfgCheckStacks   :: Bool      -- ^ Check stack bounds after each call
} deriving (Show, Eq)

defaultConfig :: Config
defaultConfig = Config {
    cfgMaxSteps = 1000000,
    cfgStackSize = defaultStackSize,
    cfgTraceEnabled = True,
    cfgCheckStacks = True
}

-- ============================================================================
-- ZAM State
-- ============================================================================

data ZAMState = ZAMState {
    -- Registers
    zamPc         :: CodeAddr,
    zamAccu       :: Value,
    zamAsp        :: ArgStack,
    zamRsp        :: RetStack,
    zamEnv        :: [Value],       -- ^ Environment (cache + heap part)
    zamCacheSize  :: Int,
    zamTp         :: Maybe Int,     -- ^ Trap frame pointer (index into rsp)
    
    -- Memory
    zamHeap       :: Heap,
    zamCode       :: BS.ByteString,
    zamGlobals    :: [Value],       -- ^ Global data
    
    -- Closure storage (simplified: codeAddr -> environment)
    zamClosures   :: [(CodeAddr, [Value])],
    
    -- Metadata
    zamStepCount  :: Int,
    zamTrace      :: [TraceEvent],
    zamConfig     :: Config
} deriving (Show)

-- | Create initial state from bytecode
initialState :: Config -> BS.ByteString -> ZAMState
initialState cfg code = ZAMState {
    zamPc = 0,
    zamAccu = valLong 0,
    zamAsp = emptyStack (cfgStackSize cfg),
    zamRsp = emptyStack (cfgStackSize cfg),
    zamEnv = [],
    zamCacheSize = 0,
    zamTp = Nothing,
    zamHeap = emptyHeap,
    zamCode = code,
    zamGlobals = replicate 32 (valLong 0),  -- Reserve some global slots
    zamClosures = [],
    zamStepCount = 0,
    zamTrace = [],
    zamConfig = cfg
}

-- ============================================================================
-- Errors and Traces
-- ============================================================================

data ZAMError
    = InvalidOpcode Word8
    | StackError StackError
    | HeapError String
    | InvalidPC CodeAddr
    | StepLimitExceeded
    | NotImplemented String
    | BytecodeError String
    deriving (Show, Eq)

data TraceEvent
    = TEPush Value
    | TEPushMark
    | TEPop
    | TEApply CodeAddr
    | TEAppTerm CodeAddr
    | TEReturn CodeAddr
    | TELet Value
    | TEEndLet Int
    | TEGrab
    | TEAccess Int Value
    | TEClosure CodeAddr
    | TEBranch Int          -- ^ offset
    | TEBranchIf Bool       -- ^ taken or not
    | TEGetGlobal Int
    | TESetGlobal Int
    | TEPrim String
    | TEPc CodeAddr
    | TEStackResize String Int Int  -- ^ whichStack oldSize newSize
    | TEError String
    deriving (Show, Eq)

-- ============================================================================
-- Execution Monad
-- ============================================================================

type ZAM = StateT ZAMState (Except ZAMError)

runZAM :: Config -> BS.ByteString -> ZAM a -> Either ZAMError (a, ZAMState)
runZAM cfg code action = runExcept $ runStateT action (initialState cfg code)

runZAM' :: Config -> ZAMState -> ZAM a -> Either ZAMError (a, ZAMState)
runZAM' cfg state action = runExcept $ runStateT action state

-- | Load a compiled @.byt@ file (see "RuntimeModel.Bytecode"): its code bytes,
-- the initial global slots and the heap holding any global blocks.
loadBytecode :: BS.ByteString -> Either ZAMError (BS.ByteString, [Value], Heap)
loadBytecode bytes = case BC.decodeBytecode bytes of
    Left err -> Left (BytecodeError err)
    Right loaded -> Right loaded

-- | Run a compiled @.byt@ file: decode its code and global data, then execute.
runBytecodeFile :: Config -> BS.ByteString -> ZAM a -> Either ZAMError (a, ZAMState)
runBytecodeFile cfg bytes action = do
    (code, globals, heap) <- loadBytecode bytes
    let state = (initialState cfg code) { zamGlobals = globals, zamHeap = heap }
    runZAM' cfg state action

-- ============================================================================
-- Core Execution Loop
-- ============================================================================

-- | Execute one step
step :: ZAM ()
step = do
    checkMajorSlice
    pc <- gets zamPc
    code <- gets zamCode
    when (pc >= 0 && pc < BS.length code) $ do
        let opcode = BS.index code pc
        modify $ \s -> s { zamPc = pc + 1 }  -- Advance past opcode
        execute opcode
        modify $ \s -> s { zamStepCount = zamStepCount s + 1 }

-- | @force_major_slice@: once more than a nursery's worth of words has been
-- allocated since the last slice, collect.  Caml Light polls this signal
-- between instructions (CHECK_SIGNALS in interp.c) and services it with
-- @minor_collection()@, which empties the nursery, rescans the ref table and
-- then advances the major cycle.  It is what keeps a program that allocates
-- only in the old generation collecting at all.
checkMajorSlice :: ZAM ()
checkMajorSlice = do
    h <- gets zamHeap
    when (hAllocatedWords h > minorHeapDefault) $ modify gcMinor

-- | Execute instruction by opcode
execute :: Word8 -> ZAM ()
execute opcode = case opcode of
    0   -> execConstByte
    1   -> execConstShort
    30  -> execAccess
    31  -> execAcc0
    32  -> execAcc1
    33  -> execAcc2
    34  -> execAcc3
    35  -> execAcc4
    36  -> execAcc5
    73  -> execPush
    75  -> execPushMark
    64  -> execLet
    65  -> execLetRec1
    66  -> execDummy
    67  -> execUpdate
    68  -> execEndLet  -- Note: takes argument
    69  -> execEndLet1
    60  -> execApply
    62  -> execAppTerm
    61  -> execReturn
    63  -> execGrab
    4   -> execClosure
    5   -> execSwitch
    6   -> execBranch
    24  -> execMakeBlock
    25  -> execMakeBlock1
    26  -> execMakeBlock2
    27  -> execMakeBlock3
    28  -> execMakeBlock4
    7   -> execBranchIf
    8   -> execBranchIfNot
    9   -> execPopBranchIfNot
    11  -> execBranchIfEq
    12  -> execBranchIfNeq
    13  -> execBranchIfLt
    14  -> execBranchIfGt
    15  -> execBranchIfLe
    16  -> execBranchIfGe
    2   -> execGetGlobal
    3   -> execSetGlobal
    -- Primitives
    82  -> execAddInt
    83  -> execSubInt
    84  -> execMulInt
    85  -> execDivInt
    86  -> execModInt
    93  -> execEq
    94  -> execNeq
    95  -> execLtInt
    96  -> execGtInt
    97  -> execLeInt
    98  -> execGeInt
    -- Stop
    58  -> execStop
    -- Float operations
    101 -> execFloatOp
    102 -> execIntOfFloat
    103 -> execFloatComp
    -- C primitive calls
    18  -> execCCall1
    19  -> execCCall2
    20  -> execCCall3
    21  -> execCCall4
    22  -> execCCall5
    23  -> execCCallN
    _   -> throwError $ InvalidOpcode opcode

-- ============================================================================
-- Memory Access Helpers
-- ============================================================================

readByte :: ZAM Word8
readByte = do
    pc <- gets zamPc
    code <- gets zamCode
    if fromIntegral pc < BS.length code
    then do
        modify $ \s -> s { zamPc = pc + 1 }
        return $ BS.index code (fromIntegral pc)
    else throwError $ InvalidPC pc

readShort :: ZAM Int16
readShort = do
    lo <- readByte
    hi <- readByte
    return $ fromIntegral lo + (fromIntegral hi `shiftL` 8)

readUShort :: ZAM Word16
readUShort = do
    lo <- readByte
    hi <- readByte
    return $ fromIntegral lo + (fromIntegral hi `shiftL` 8)

advancePC :: Int -> ZAM ()
advancePC n = modify $ \s -> s { zamPc = zamPc s + n }

traceEvent :: TraceEvent -> ZAM ()
traceEvent ev = do
    cfg <- gets zamConfig
    when (cfgTraceEnabled cfg) $ 
        modify $ \s -> s { zamTrace = ev : zamTrace s }

-- ============================================================================
-- Cache/Environment Access
-- ============================================================================

-- | Access value by de Bruijn index
-- Simplified: just read from zamEnv at index n
-- (Full ZAM has cache on return stack, but this works for semantics)
getCacheValue :: Int -> ZAM Value
getCacheValue n = do
    env <- gets zamEnv
    pc <- gets zamPc
    accu <- gets zamAccu
    if n < length env
    then return (env !! n)
    else do
        trace <- gets zamTrace
        closures <- gets zamClosures
        error $ "Env index " ++ show n ++ " out of bounds, env size = " ++ show (length env) ++ 
                " at PC=" ++ show pc ++ " accu=" ++ show accu ++
                "\nClosures: " ++ show closures ++
                "\nLast 20 trace events: " ++ show (take 20 $ reverse trace)

setCacheValue :: Int -> Value -> ZAM ()
setCacheValue n val = do
    cacheSize <- gets zamCacheSize
    rsp <- gets zamRsp
    
    if n < cacheSize
    then do
        -- Update in cache
        case stackPoke n (FReturn $ ReturnFrame 0 [val] 0) rsp of
            Right rsp' -> modify $ \s -> s { zamRsp = rsp' }
            Left err -> throwError $ StackError err
    else do
        -- Update in environment
        let envIdx = n - cacheSize
        modify $ \s -> s { zamEnv = updateAt envIdx val (zamEnv s) }
  where
    updateAt i x xs = take i xs ++ [x] ++ drop (i + 1) xs

-- ============================================================================
-- Heap allocation and minor collection
-- ============================================================================

-- | Allocate a block of @size@ fields with the given tag.
--
-- Small blocks are bump-allocated in the nursery (@Alloc_small@ in memory.h).
-- When the nursery has no room, a minor collection empties it first and the
-- allocation is retried; a block larger than @Max_young_wosize@, or one that
-- still does not fit after a collection, goes straight into the old generation
-- (@alloc_shr@).
allocBlock :: Int -> Tag -> [Value] -> ZAM Value
allocBlock size tag fields
    | size > maxYoungWosize = allocOld
    | otherwise = do
        heap <- gets zamHeap
        if youngRoom heap size
            then allocYoung
            else do
                modify gcMinor
                heap' <- gets zamHeap
                if youngRoom heap' size then allocYoung else allocOld
  where
    allocYoung = do
        heap <- gets zamHeap
        let (addr, heap') = heapAllocSmall heap size tag fields
        modify $ \s -> s { zamHeap = heap' }
        return (addrValue addr)
    allocOld = do
        heap <- gets zamHeap
        let (addr, heap') = heapAlloc heap size tag fields
        modify $ \s -> s { zamHeap = heap' }
        return (addrValue addr)

-- | Allocate a closure: field 0 is the code pointer, field 1 onwards the
-- environment (@Alloc_small(accu, Closure_wosize, Closure_tag)@ in interp.c).
allocClosure :: CodeAddr -> [Value] -> ZAM Value
allocClosure targetAddr env =
    allocBlock (1 + length env) closureTag (valLong targetAddr : env)

-- | Store a value into a field of a heap block: the remembered-set half of
-- Caml Light's @Modify@ (memory.h).  When the block is in the old generation
-- and the value is in the nursery while the old value was not, the field is
-- recorded in the ref table, so the next minor collection oldifies it.  The
-- marking half of the barrier (@darken@) belongs to the major collector.
storeField :: Addr -> Int -> Value -> ZAM ()
storeField addr idx val = do
    heap <- gets zamHeap
    modify $ \s -> s { zamHeap = heapModify heap addr idx val }

-- | The roots of the heap in a ZAM state (Caml Light's @local_roots@ in
-- roots.c): the accumulator, the argument stack with its MARK sentinels, the
-- environment saved in every return and trap frame, the current environment
-- and the globals.
zamRoots :: ZAMState -> [Value]
zamRoots s = zamRootsList (zamAccu s) (zamAsp s) (zamRsp s) (zamEnv s) (zamGlobals s)

-- | The same root set, given the registers separately, so the minor collector
-- can hand the major collector the roots it has just promoted.
zamRootsList :: Value -> ArgStack -> RetStack -> [Value] -> [Value] -> [Value]
zamRootsList accu asp rsp env globals =
    accu
    : filter (/= markValue) (stackToList asp)
    ++ concatMap frameEnv (stackToList rsp)
    ++ env
    ++ globals
  where
    frameEnv (FReturn rf) = rfEnv rf
    frameEnv (FTrap tf)   = tfEnv tf

-- | A minor collection over the ZAM roots (@minor_collection@ in minor_gc.c):
-- promote the roots out of the nursery, re-scan the remembered set (the ref
-- table), then restart the nursery.
--
-- The roots are registers and stacks rather than one list, so each is promoted
-- in place instead of going through 'minorCollection'.
gcMinor :: ZAMState -> ZAMState
gcMinor s = s {
    zamAccu = accu',
    zamAsp = asp',
    zamRsp = rsp',
    zamEnv = env',
    zamGlobals = globals',
    zamHeap = heap''
}
  where
    heap0 = zamHeap s
    (heap1, accu') = oldifyOne heap0 (zamAccu s)
    (heap2, asp') = oldifyArgStack heap1 (zamAsp s)
    (heap3, rsp') = oldifyRetStack heap2 (zamRsp s)
    (heap4, env') = oldifyMany heap3 (zamEnv s)
    (heap5, globals') = oldifyMany heap4 (zamGlobals s)
    heap' = resetNursery (oldifyRefTable heap5)
    -- The major cycle advances after every minor collection, paced by the
    -- words allocated since the last slice (@major_collection_slice@ in
    -- major_gc.c).  The roots it darkens are the ones just promoted.
    heap'' = majorCollectionSlice heap' (zamRootsList accu' asp' rsp' env' globals')

    oldifyOne heap v = let (v', heap') = oldify heap v in (heap', v')

    -- MARK is a sentinel on the argument stack, not a heap value.
    oldifyArgStack heap asp =
        let step h v = if v == markValue then (h, v) else oldifyOne h v
            (heap', contents) = mapAccumL step heap (sContents asp)
        in (heap', asp { sContents = contents })

    oldifyRetStack heap rsp =
        let step h frame = case frame of
                FReturn rf ->
                    let (h', env) = oldifyMany h (rfEnv rf)
                    in (h', FReturn rf { rfEnv = env })
                FTrap tf ->
                    let (h', env) = oldifyMany h (tfEnv tf)
                    in (h', FTrap tf { tfEnv = env })
            (heap', frames) = mapAccumL step heap (sContents rsp)
        in (heap', rsp { sContents = frames })

-- ============================================================================
-- Instruction Implementations
-- ============================================================================

-- CONSTBYTE: load raw byte into accu (Caml Light semantics)
-- The byte value is already the tagged integer representation
execConstByte :: ZAM ()
execConstByte = do
    pc <- gets zamPc
    b <- readByte
    let val = Value (fromIntegral b)
    modify $ \s -> s { zamAccu = val }
    traceEvent $ TEPc (pc - 1)
    traceEvent $ TEPrim $ "CONSTBYTE " ++ show b

-- CONSTSHORT: load raw 16-bit value into accu (Caml Light semantics)
-- The short value is already the tagged integer representation
execConstShort :: ZAM ()
execConstShort = do
    s <- readShort
    let val = Value (fromIntegral s)
    modify $ \s' -> s' { zamAccu = val }
    traceEvent $ TEPrim $ "CONSTSHORT " ++ show s

-- ACCESS n: load variable at index n
execAccess :: ZAM ()
execAccess = do
    n <- fromIntegral <$> readByte
    val <- getCacheValue n
    modify $ \s -> s { zamAccu = val }
    traceEvent $ TEAccess n val

execAcc0, execAcc1, execAcc2, execAcc3, execAcc4, execAcc5 :: ZAM ()
execAcc0 = execAccN 0
execAcc1 = execAccN 1
execAcc2 = execAccN 2
execAcc3 = execAccN 3
execAcc4 = execAccN 4
execAcc5 = execAccN 5

execAccN :: Int -> ZAM ()
execAccN n = do
    val <- getCacheValue n
    modify $ \s -> s { zamAccu = val }
    traceEvent $ TEAccess n val

-- PUSH: push accumulator to argument stack
execPush :: ZAM ()
execPush = do
    accu <- gets zamAccu
    asp <- gets zamAsp
    case stackPush accu asp of
        Right asp' -> do
            modify $ \s -> s { zamAsp = asp' }
            traceEvent $ TEPush accu
        Left err -> throwError $ StackError err

-- PUSHMARK: push MARK sentinel to argument stack
execPushMark :: ZAM ()
execPushMark = do
    asp <- gets zamAsp
    case stackPush markValue asp of
        Right asp' -> do
            modify $ \s -> s { zamAsp = asp' }
            traceEvent TEPushMark
        Left err -> throwError $ StackError err

-- LET: push accumulator to cache (return stack)
execLet :: ZAM ()
execLet = do
    accu <- gets zamAccu
    modify $ \s -> s { 
        zamEnv = accu : zamEnv s,
        zamCacheSize = zamCacheSize s + 1
    }
    traceEvent $ TELet accu

-- ENDLET n: pop n values from environment
execEndLet :: ZAM ()
execEndLet = do
    n <- fromIntegral <$> readByte
    execEndLetN n

execEndLet1 :: ZAM ()
execEndLet1 = execEndLetN 1

execEndLetN :: Int -> ZAM ()
execEndLetN n = do
    cacheSize <- gets zamCacheSize
    if cacheSize >= n
    then do
        -- Pop from cache
        modify $ \s -> s {
            zamCacheSize = zamCacheSize s - n,
            zamEnv = drop n (zamEnv s)
        }
    else do
        -- Pop from environment
        modify $ \s -> s {
            zamCacheSize = 0,
            zamEnv = drop n (zamEnv s)
        }
    traceEvent $ TEEndLet n

-- APPLY: function application
execApply :: ZAM ()
execApply = do
    accu <- gets zamAccu      -- Closure
    pc <- gets zamPc
    env <- gets zamEnv
    cacheSize <- gets zamCacheSize
    rsp <- gets zamRsp
    asp <- gets zamAsp
    
    -- Pop argument from arg stack
    (arg, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    
    -- Push return frame
    -- Note: pc has already been advanced by 1 in step(), so pc is the return address
    let retFrame = FReturn $ ReturnFrame pc env cacheSize
    case stackPush retFrame rsp of
        Right rsp' -> do
            -- Get closure code and environment
            (codeAddr, closureEnv) <- decodeClosure' accu
            
            -- Set up new state
            let newEnv = arg : closureEnv
            
            -- DEBUG
            traceEvent $ TEPrim $ "APPLY arg=" ++ show arg
            
            modify $ \s -> s {
                zamPc = codeAddr,
                zamEnv = newEnv,
                zamCacheSize = 1,
                zamRsp = rsp',
                zamAsp = asp'
            }
            
            -- Check stacks
            checkAndResizeStacks
            
            traceEvent $ TEApply codeAddr
        Left err -> throwError $ StackError err

-- | Decode a closure value to get code address and environment
-- Handles both block pointers (heap-allocated closures) and raw code addresses
decodeClosure' :: Value -> ZAM (CodeAddr, [Value])
decodeClosure' val
    | isBlock val = do
        -- Block pointer: look up in heap
        let addr = Addr (fromIntegral (unValue val `div` 2))
        heap <- gets zamHeap
        case heapLookup heap addr of
            Just block -> do
                let (codeAddr, env) = decodeClosure block
                return (codeAddr, env)
            Nothing -> throwError $ HeapError $ "Invalid closure address: " ++ show addr
    | otherwise = do
        -- Raw code address (integer)
        let codeAddr = fromIntegral (unValue val)
        closures <- gets zamClosures
        -- Find the environment for this closure
        case lookup codeAddr closures of
            Just env -> return (codeAddr, env)
            Nothing -> return (codeAddr, [])  -- Fallback for non-recursive closures

-- APPTERM: tail call
execAppTerm :: ZAM ()
execAppTerm = do
    accu <- gets zamAccu
    cacheSize <- gets zamCacheSize
    rsp <- gets zamRsp
    asp <- gets zamAsp
    
    -- Pop argument
    (arg, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    
    -- Pop current cache (tail call optimization)
    -- In real ZAM: rsp += cache_size
    (codeAddr, closureEnv) <- decodeClosure' accu
    
    modify $ \s -> s {
        zamPc = codeAddr,
        zamEnv = arg : closureEnv,
        zamCacheSize = 1,
        zamAsp = asp'
        -- Note: rsp unchanged (tail call reuses frame)
    }
    
    checkAndResizeStacks
    traceEvent $ TEAppTerm codeAddr

-- RETURN: return from function
execReturn :: ZAM ()
execReturn = do
    accu <- gets zamAccu
    asp <- gets zamAsp
    cacheSize <- gets zamCacheSize
    rsp <- gets zamRsp
    
    -- DEBUG
    traceEvent $ TEPrim $ "RETURN accu=" ++ show accu
    
    -- Check for MARK on arg stack
    case stackPeek 0 asp of
        Right v | v == markValue -> do
            -- Normal return - pop the MARK from arg stack
            let asp' = case stackPop asp of
                    Right (_, stack) -> stack
                    Left _ -> asp
            case stackPop rsp of
                Right (FReturn rf, rsp') -> do
                    modify $ \s -> s {
                        zamPc = rfPc rf,
                        zamEnv = rfEnv rf,
                        zamCacheSize = rfCacheSize rf,
                        zamRsp = rsp',
                        zamAsp = asp',
                        zamAccu = accu
                    }
                    traceEvent $ TEReturn (rfPc rf)
                Right (FTrap _, _) -> 
                    throwError $ StackError (error "Expected return frame, got trap frame")
                Left err -> throwError $ StackError err
        _ -> 
            -- No MARK, fall through to APPTERM
            execAppTerm

-- GRAB: grab argument from stack or create partial application
execGrab :: ZAM ()
execGrab = do
    asp <- gets zamAsp
    rsp <- gets zamRsp
    cacheSize <- gets zamCacheSize
    env <- gets zamEnv
    pc <- gets zamPc
    
    case stackPeek 0 asp of
        Right v | v /= markValue -> do
            -- Have argument: pop to environment
            (arg, asp') <- case stackPop asp of
                Right x -> return x
                Left err -> throwError $ StackError err
            
            modify $ \s -> s {
                zamEnv = arg : zamEnv s,
                zamCacheSize = zamCacheSize s + 1,
                zamAsp = asp'
            }
            traceEvent TEGrab
        _ -> do
            -- No more arguments: create partial application closure
            -- In C: create closure and return
            modify $ \s -> s { zamAccu = valLong 0 }  -- Placeholder
            traceEvent $ TEPrim "PARTIAL_APPLY"

-- CLOSURE: create closure
execClosure :: ZAM ()
execClosure = do
    offset <- readShort
    pc <- gets zamPc  -- Get PC after reading offset
    env <- gets zamEnv
    cacheSize <- gets zamCacheSize
    
    let targetAddr = fromIntegral pc + fromIntegral offset - 2
    
    -- Get cached values from environment (first 'cacheSize' elements)
    let (cacheValues, restEnv) = splitAt cacheSize env
    
    -- Allocate closure in the nursery (like CUR does)
    closureVal <- allocClosure targetAddr (cacheValues ++ restEnv)
    
    modify $ \s -> s { 
        zamAccu = closureVal,
        zamClosures = (targetAddr, cacheValues ++ restEnv) : zamClosures s
    }
    traceEvent $ TEClosure targetAddr

-- BRANCH: unconditional jump
execBranch :: ZAM ()
execBranch = do
    offset <- readShort
    pc <- gets zamPc  -- Get PC after reading offset
    let newPc = fromIntegral pc + fromIntegral offset - 2
    modify $ \s -> s { zamPc = newPc }
    traceEvent $ TEBranch (fromIntegral offset)

-- BRANCHIF: conditional jump (if non-zero)
execBranchIf :: ZAM ()
execBranchIf = do
    accu <- gets zamAccu
    offset <- readShort
    let taken = longVal accu /= 0
    when taken $ do
        pc <- gets zamPc
        modify $ \s -> s { zamPc = fromIntegral pc + fromIntegral offset - 2 }
    traceEvent $ TEBranchIf taken

-- BRANCHIFNOT: conditional jump (if zero)
execBranchIfNot :: ZAM ()
execBranchIfNot = do
    accu <- gets zamAccu
    offset <- readShort
    let taken = longVal accu == 0
    when taken $ do
        pc <- gets zamPc
        modify $ \s -> s { zamPc = fromIntegral pc + fromIntegral offset - 2 }
    traceEvent $ TEBranchIf (not taken)

-- POPBRANCHIFNOT: pop and branch if zero
execPopBranchIfNot :: ZAM ()
execPopBranchIfNot = do
    offset <- readShort
    asp <- gets zamAsp
    (val, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    let taken = longVal val == 0
    modify $ \s -> s { zamAsp = asp' }
    when taken $ do
        pc <- gets zamPc
        modify $ \s -> s { zamPc = fromIntegral pc + fromIntegral offset - 2 }
    traceEvent $ TEBranchIf taken

-- BRANCHIFEQ: branch if equal
execBranchIfEq :: ZAM ()
execBranchIfEq = do
    accu <- gets zamAccu
    offset <- readShort
    -- Pop comparison value from stack
    asp <- gets zamAsp
    (cmpVal, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    let taken = accu == cmpVal
    modify $ \s -> s { zamAsp = asp' }
    when taken $ do
        pc <- gets zamPc
        modify $ \s -> s { zamPc = fromIntegral pc + fromIntegral offset - 2 }
    traceEvent $ TEBranchIf taken

-- BRANCHIFNEQ: branch if not equal
execBranchIfNeq :: ZAM ()
execBranchIfNeq = do
    accu <- gets zamAccu
    offset <- readShort
    asp <- gets zamAsp
    (cmpVal, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    let taken = accu /= cmpVal
    modify $ \s -> s { zamAsp = asp' }
    when taken $ do
        pc <- gets zamPc
        modify $ \s -> s { zamPc = fromIntegral pc + fromIntegral offset - 2 }
    traceEvent $ TEBranchIf taken

-- BRANCHIFLT: branch if less than
execBranchIfLt :: ZAM ()
execBranchIfLt = do
    accu <- gets zamAccu
    offset <- readShort
    asp <- gets zamAsp
    (cmpVal, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    let taken = longVal accu < longVal cmpVal
    modify $ \s -> s { zamAsp = asp' }
    when taken $ do
        pc <- gets zamPc
        modify $ \s -> s { zamPc = fromIntegral pc + fromIntegral offset - 2 }
    traceEvent $ TEBranchIf taken

-- BRANCHIFGT: branch if greater than
execBranchIfGt :: ZAM ()
execBranchIfGt = do
    accu <- gets zamAccu
    offset <- readShort
    asp <- gets zamAsp
    (cmpVal, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    -- For comparison: if cmpVal is a block (closure), treat as 0
    let cmpInt = if isBlock cmpVal then 0 else longVal cmpVal
    let accInt = longVal accu
    let taken = accInt > cmpInt
    traceEvent $ TEPrim $ "GT " ++ show accInt ++ " > " ++ show cmpInt ++ " = " ++ show taken
    modify $ \s -> s { zamAsp = asp' }
    when taken $ do
        pc <- gets zamPc
        -- Branch target = current PC (after offset) + offset - 2
        -- The offset is relative to the end of the instruction
        modify $ \s -> s { zamPc = fromIntegral pc + fromIntegral offset - 2 }
    traceEvent $ TEBranchIf taken

-- BRANCHIFLE: branch if less or equal
execBranchIfLe :: ZAM ()
execBranchIfLe = do
    accu <- gets zamAccu
    offset <- readShort
    asp <- gets zamAsp
    (cmpVal, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    -- For comparison: if cmpVal is a block (closure), treat as 0
    let cmpInt = if isBlock cmpVal then 0 else longVal cmpVal
    let taken = longVal accu <= cmpInt
    modify $ \s -> s { zamAsp = asp' }
    when taken $ do
        pc <- gets zamPc
        modify $ \s -> s { zamPc = fromIntegral pc + fromIntegral offset - 2 }
    traceEvent $ TEBranchIf taken

-- BRANCHIFGE: branch if greater or equal
execBranchIfGe :: ZAM ()
execBranchIfGe = do
    accu <- gets zamAccu
    offset <- readShort
    asp <- gets zamAsp
    (cmpVal, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    let taken = longVal accu >= longVal cmpVal
    modify $ \s -> s { zamAsp = asp' }
    when taken $ do
        pc <- gets zamPc
        modify $ \s -> s { zamPc = fromIntegral pc + fromIntegral offset - 2 }
    traceEvent $ TEBranchIf taken

-- MAKEBLOCK: create block with n elements
execMakeBlock :: ZAM ()
execMakeBlock = do
    size <- fromIntegral <$> readShort
    tag <- readByte
    -- Simplified: just create a placeholder value
    modify $ \s -> s { zamAccu = valLong (fromIntegral tag) }
    traceEvent $ TEPrim "MAKEBLOCK"

-- MAKEBLOCK1: create block with 1 element
execMakeBlock1 :: ZAM ()
execMakeBlock1 = do
    -- Pop 1 element from stack, create block
    asp <- gets zamAsp
    (elem, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    -- Simplified block creation
    modify $ \s -> s { zamAccu = elem, zamAsp = asp' }
    traceEvent $ TEPrim "MAKEBLOCK1"

-- MAKEBLOCK2: create block with 2 elements
execMakeBlock2 :: ZAM ()
execMakeBlock2 = do
    asp <- gets zamAsp
    (e1, asp1) <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    (e2, asp2) <- case stackPop asp1 of
        Right x -> return x
        Left err -> throwError $ StackError err
    -- Simplified: just use first element as representative
    modify $ \s -> s { zamAccu = e1, zamAsp = asp2 }
    traceEvent $ TEPrim "MAKEBLOCK2"

-- MAKEBLOCK3: create block with 3 elements
execMakeBlock3 :: ZAM ()
execMakeBlock3 = do
    asp <- gets zamAsp
    (_, asp1) <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    (_, asp2) <- case stackPop asp1 of
        Right x -> return x
        Left err -> throwError $ StackError err
    (e3, asp3) <- case stackPop asp2 of
        Right x -> return x
        Left err -> throwError $ StackError err
    modify $ \s -> s { zamAccu = e3, zamAsp = asp3 }
    traceEvent $ TEPrim "MAKEBLOCK3"

-- MAKEBLOCK4: create block with 4 elements
execMakeBlock4 :: ZAM ()
execMakeBlock4 = do
    asp <- gets zamAsp
    (_, asp1) <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    (_, asp2) <- case stackPop asp1 of
        Right x -> return x
        Left err -> throwError $ StackError err
    (_, asp3) <- case stackPop asp2 of
        Right x -> return x
        Left err -> throwError $ StackError err
    (e4, asp4) <- case stackPop asp3 of
        Right x -> return x
        Left err -> throwError $ StackError err
    modify $ \s -> s { zamAccu = e4, zamAsp = asp4 }
    traceEvent $ TEPrim "MAKEBLOCK4"

-- SWITCH: multi-way branch
execSwitch :: ZAM ()
execSwitch = do
    -- Read offset table
    offset <- readShort
    -- For now, just skip - this is a simplified implementation
    -- Real implementation would look up the accumulator in a jump table
    traceEvent $ TEPrim "SWITCH"

-- LETREC1: recursive let binding
-- C equivalent: Alloc_small(accu, Closure_wosize, Closure_tag);
--               Field(accu,0) = Field(accu,1) = Atom(0);
--               *--rsp = accu; cache_size++; heapify_env();
--               Code_val(accu) = pc + s16pc;
--               Modify(&Env_val(accu), env);
--               pc += SHORT;
execLetRec1 :: ZAM ()
execLetRec1 = do
    -- Read function offset
    offset <- readShort
    pc <- gets zamPc  -- PC after reading offset
    env <- gets zamEnv
    cacheSize <- gets zamCacheSize
    
    let targetAddr = fromIntegral pc + fromIntegral offset
    
    -- Get the first 'cacheSize' elements from env (these are the cached values)
    let (cacheValues, restEnv) = splitAt cacheSize env
        env0 = cacheValues ++ restEnv
    
    -- Step 1: Allocate the closure in the nursery, sized for the recursive
    -- environment, with a placeholder in the slot that will hold the closure
    -- itself (Field(accu, 0) = Field(accu, 1) = Atom(0) in C).
    closureVal <- allocBlock (2 + length env0) closureTag
                    (valLong targetAddr : valLong 0 : env0)
    
    -- Step 2: The recursive environment (closure :: cacheValues ++ restEnv).
    let recursiveEnv = closureVal : env0
        closureAddr = blockAddr closureVal
    
    -- Step 3: Store the closure into its own environment slot
    -- (Modify(&Env_val(accu), env) in C).  The block is young, so the write
    -- barrier records nothing.
    storeField closureAddr 1 closureVal
    
    -- Step 4: Update state with the closure and recursive environment
    modify $ \s -> s {
        zamAccu = closureVal,
        zamEnv = recursiveEnv,
        zamCacheSize = cacheSize + 1,
        zamClosures = (targetAddr, recursiveEnv) : zamClosures s
    }
    traceEvent $ TEClosure targetAddr
    
    -- Note: PC already advanced by readShort

-- DUMMY: create dummy value for recursive definitions
execDummy :: ZAM ()
execDummy = do
    size <- readByte
    -- Create a dummy value (null pointer equivalent)
    modify $ \s -> s { zamAccu = valLong 0 }
    traceEvent $ TEPrim "DUMMY"

-- UPDATE: update a dummy value (for recursive definitions)
execUpdate :: ZAM ()
execUpdate = do
    -- Pop closure from stack
    asp <- gets zamAsp
    (closure, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    
    -- Get current accumulator (the dummy to update)
    dummy <- gets zamAccu
    env <- gets zamEnv
    heap <- gets zamHeap
    
    -- Update the accumulator to the closure
    -- Also update the environment if the dummy was the first element
    let newEnv = case env of
            (d:rest) -> if d == dummy then closure : rest else env
            _ -> env
    
    -- Update the closure in the heap with the recursive environment
    let heap' = if isBlock closure
        then heapModifyClosureEnv heap (blockAddr closure) newEnv
        else heap
    
    -- Also update the closure storage to use the new environment
    closures <- gets zamClosures
    let newClosures = map (\(addr, cenv) -> 
            if not (null cenv) && head cenv == dummy 
            then (addr, newEnv)  -- Update closure environment
            else (addr, cenv)) closures
    
    modify $ \s -> s { 
        zamAccu = closure, 
        zamAsp = asp',
        zamEnv = newEnv,
        zamHeap = heap',
        zamClosures = newClosures
    }
    traceEvent $ TEPrim "UPDATE"

-- GETGLOBAL: load from global slot
execGetGlobal :: ZAM ()
execGetGlobal = do
    slot <- fromIntegral <$> readShort
    globals <- gets zamGlobals
    if slot < length globals
    then do
        modify $ \s -> s { zamAccu = globals !! slot }
        traceEvent $ TEGetGlobal slot
    else throwError $ HeapError "Global slot out of bounds"

-- SETGLOBAL: store to global slot
execSetGlobal :: ZAM ()
execSetGlobal = do
    slot <- fromIntegral <$> readShort
    accu <- gets zamAccu
    modify $ \s -> s { 
        zamGlobals = updateAt slot accu (zamGlobals s)
    }
    traceEvent $ TESetGlobal slot
  where
    updateAt i x xs = take i xs ++ [x] ++ drop (i + 1) xs

-- ============================================================================
-- Primitive Operations
-- ============================================================================

execAddInt, execSubInt, execMulInt, execDivInt, execModInt :: ZAM ()
execAddInt = execBinOp "+" (+)
execSubInt = execBinOp "-" (-)
execMulInt = execBinOp "*" (*)
execDivInt = execBinOp "/" div
execModInt = execBinOp "%" mod

execEq, execNeq, execLtInt, execGtInt, execLeInt, execGeInt :: ZAM ()
execEq = execCompOp "==" (==)
execNeq = execCompOp "!=" (/=)
execLtInt = execCompOp "<" (<)
execGtInt = execCompOp ">" (>)
execLeInt = execCompOp "<=" (<=)
execGeInt = execCompOp ">=" (>=)

execBinOp :: String -> (Int -> Int -> Int) -> ZAM ()
execBinOp name op = do
    asp <- gets zamAsp
    (b, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    a <- gets zamAccu
    let result = valLong (longVal a `op` longVal b)
    modify $ \s -> s { zamAccu = result, zamAsp = asp' }
    traceEvent $ TEPrim $ name ++ " " ++ show (longVal result)

execCompOp :: String -> (Int -> Int -> Bool) -> ZAM ()
execCompOp name op = do
    asp <- gets zamAsp
    (b, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    a <- gets zamAccu
    -- Note: b was pushed first, a is in accu (second)
    -- So we want: b `op` a (e.g., 5 < 10)
    let result = valLong (if longVal b `op` longVal a then 1 else 0)
    modify $ \s -> s { zamAccu = result, zamAsp = asp' }
    traceEvent $ TEPrim $ name ++ " " ++ show (longVal result)

-- ============================================================================
-- Float Operations
-- ============================================================================

-- | Execute a float operation (opcode 101 with sub-opcode)
execFloatOp :: ZAM ()
execFloatOp = do
    sub <- readByte
    case sub of
        0 -> execFloatOfInt    -- int -> float
        1 -> execNegFloat      -- unary negation
        2 -> execBinFloatOp "+" (+)
        3 -> execBinFloatOp "-" (-)
        4 -> execBinFloatOp "*" (*)
        5 -> execBinFloatOp "/" (/)
        _ -> throwError $ InvalidOpcode 101

-- | Convert int in accu to float
execFloatOfInt :: ZAM ()
execFloatOfInt = do
    a <- gets zamAccu
    let d = fromIntegral (longVal a) :: Double
    modify $ \s -> s { zamAccu = makeFloatValue d }
    traceEvent $ TEPrim "float_of_int"

-- | Convert float in accu to int
execIntOfFloat :: ZAM ()
execIntOfFloat = do
    -- For now: float is stored as raw bits in accu
    -- In full implementation, would decode from heap block
    a <- gets zamAccu
    let d = V.decodeFloatVal a
    modify $ \s -> s { zamAccu = valLong (round d) }
    traceEvent $ TEPrim "int_of_float"

-- | Unary float negation
execNegFloat :: ZAM ()
execNegFloat = do
    a <- gets zamAccu
    let d = V.decodeFloatVal a
    modify $ \s -> s { zamAccu = makeFloatValue (-d) }
    traceEvent $ TEPrim "neg_float"

-- | Binary float operation
execBinFloatOp :: String -> (Double -> Double -> Double) -> ZAM ()
execBinFloatOp name op = do
    asp <- gets zamAsp
    (b, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    a <- gets zamAccu
    let da = V.decodeFloatVal a
    let db = V.decodeFloatVal b
    let result = makeFloatValue (da `op` db)
    modify $ \s -> s { zamAccu = result, zamAsp = asp' }
    traceEvent $ TEPrim $ "f" ++ name ++ " " ++ show (da `op` db)

-- | Float comparison (opcode 103 with sub-opcode for test type)
execFloatComp :: ZAM ()
execFloatComp = do
    -- For now, just pop and compare as a simple equality test
    -- Full implementation would read sub-opcode for comparison type
    asp <- gets zamAsp
    (b, asp') <- case stackPop asp of
        Right x -> return x
        Left err -> throwError $ StackError err
    a <- gets zamAccu
    let da = V.decodeFloatVal a
    let db = V.decodeFloatVal b
    let result = valLong (if da == db then 1 else 0)
    modify $ \s -> s { zamAccu = result, zamAsp = asp' }
    traceEvent $ TEPrim "float_comp"

-- STOP: halt execution
execStop :: ZAM ()
execStop = do
    traceEvent $ TEPrim "STOP"
    -- Set PC past end of code
    code <- gets zamCode
    modify $ \s -> s { zamPc = BS.length code }

-- ============================================================================
-- C Primitive Calls
-- ============================================================================

-- | C primitive table: maps primitive index to function
-- This is a simplified version - full table would have all Caml Light primitives
-- | Helper: extract a numeric value (int or float) as Double
extractDouble :: Value -> Double
extractDouble v
    | isInt v   = fromIntegral (longVal v)
    | otherwise = 0.0  -- For blocks, would need heap lookup

-- | Helper: create a float value from Double
-- Stores as raw bits in a Value (to be placed in a float block)
makeFloatValue :: Double -> Value
makeFloatValue d = V.encodeFloatVal d

cPrimTable :: [(Word16, [Value] -> ZAM Value)]
cPrimTable =
    [ (0, \args -> return $ valLong 0)  -- Placeholder
    -- output_int: prints integer to stdout, returns unit (0)
    , (48, \args -> case args of
          (val:_) -> do
              let n = longVal val
              traceEvent $ TEPrim $ "output_int " ++ show n
              return $ valLong 0
          _ -> return $ valLong 0)
    -- Math primitives (index range 100-119)
    -- exp: Double -> Double
    , (100, \args -> case args of
          (v:_) -> return $ makeFloatValue (exp (extractDouble v))
          _ -> return $ makeFloatValue 0.0)
    -- log: Double -> Double
    , (101, \args -> case args of
          (v:_) -> let x = extractDouble v in
                   return $ makeFloatValue (if x > 0 then log x else 0.0)
          _ -> return $ makeFloatValue 0.0)
    -- sqrt: Double -> Double
    , (102, \args -> case args of
          (v:_) -> let x = extractDouble v in
                   return $ makeFloatValue (if x >= 0 then sqrt x else 0.0)
          _ -> return $ makeFloatValue 0.0)
    -- pow: Double -> Double -> Double
    , (103, \args -> case args of
          (v1:v2:_) -> return $ makeFloatValue (extractDouble v1 ** extractDouble v2)
          _ -> return $ makeFloatValue 0.0)
    -- sin: Double -> Double
    , (104, \args -> case args of
          (v:_) -> return $ makeFloatValue (sin (extractDouble v))
          _ -> return $ makeFloatValue 0.0)
    -- cos: Double -> Double
    , (105, \args -> case args of
          (v:_) -> return $ makeFloatValue (cos (extractDouble v))
          _ -> return $ makeFloatValue 0.0)
    -- tan: Double -> Double
    , (106, \args -> case args of
          (v:_) -> return $ makeFloatValue (tan (extractDouble v))
          _ -> return $ makeFloatValue 0.0)
    -- log10: Double -> Double
    , (118, \args -> case args of
          (v:_) -> let x = extractDouble v in
                   return $ makeFloatValue (if x > 0 then logBase 10 x else 0.0)
          _ -> return $ makeFloatValue 0.0)
    -- abs_float: Double -> Double
    , (117, \args -> case args of
          (v:_) -> return $ makeFloatValue (abs (extractDouble v))
          _ -> return $ makeFloatValue 0.0)
    -- int_of_float: Double -> Int
    , (107, \args -> case args of
          (v:_) -> return $ valLong (round (extractDouble v))
          _ -> return $ valLong 0)
    -- float_of_int: Int -> Double
    , (108, \args -> case args of
          (v:_) -> return $ makeFloatValue (fromIntegral (longVal v))
          _ -> return $ makeFloatValue 0.0)
    -- Array primitives (index range 200-203)
    -- make_array: size, init_val -> array
    , (200, \args -> case args of
          (sizeVal:initVal:_) -> do
              let n = longVal sizeVal
              let fields = replicate n initVal
              -- Arrays are tag-0 blocks: their fields are pointer values and
              -- the collector scans them.
              allocBlock n 0 fields
          _ -> return $ valLong 0)
    -- array_get: arr, index -> element
    , (201, \args -> case args of
          (arrVal:idxVal:_) -> do
              let addr = blockAddr arrVal
              let idx = longVal idxVal
              heap <- gets zamHeap
              case heapLookup heap addr of
                  Just (Block _ fields) | idx >= 0 && idx < length fields ->
                      return $ fields !! idx
                  _ -> return $ valLong 0
          _ -> return $ valLong 0)
    -- array_set: arr, index, value -> unit
    , (202, \args -> case args of
          (arrVal:idxVal:val:_) -> do
              let addr = blockAddr arrVal
              let idx = longVal idxVal
              heap <- gets zamHeap
              case heapLookup heap addr of
                  Just (Block _ fields) | idx >= 0 && idx < length fields -> do
                      storeField addr idx val
                      return $ valLong 0
                  _ -> return $ valLong 0
          _ -> return $ valLong 0)
    -- array_length: arr -> length
    , (203, \args -> case args of
          (arrVal:_) -> do
              let addr = blockAddr arrVal
              heap <- gets zamHeap
              case heapLookup heap addr of
                  Just (Block (Header n _ _) _) -> return $ valLong n
                  _ -> return $ valLong 0
          _ -> return $ valLong 0)
    ]

-- | Look up a C primitive by index
lookupCPrim :: Word16 -> [Value] -> ZAM Value
lookupCPrim idx args = case lookup idx cPrimTable of
    Just f  -> f args
    Nothing -> do
        traceEvent $ TEError $ "Unknown C primitive: " ++ show idx
        -- Return 0 for unknown primitives (graceful degradation)
        return $ valLong 0

-- C_CALL1: call C primitive with 1 argument (in accu)
execCCall1 :: ZAM ()
execCCall1 = do
    idx <- readUShort
    accu <- gets zamAccu
    result <- lookupCPrim idx [accu]
    modify $ \s -> s { zamAccu = result }
    traceEvent $ TEPrim $ "C_CALL1 " ++ show idx ++ " -> " ++ show result

-- C_CALL2: call C primitive with 2 arguments (accu + asp[0])
execCCall2 :: ZAM ()
execCCall2 = do
    idx <- readUShort
    accu <- gets zamAccu
    asp <- gets zamAsp
    (arg1, asp') <- case stackPop asp of
        Right x  -> return x
        Left err -> throwError $ StackError err
    result <- lookupCPrim idx [accu, arg1]
    modify $ \s -> s { zamAccu = result, zamAsp = asp' }
    traceEvent $ TEPrim $ "C_CALL2 " ++ show idx ++ " -> " ++ show result

-- C_CALL3: call C primitive with 3 arguments (accu + asp[0..1])
execCCall3 :: ZAM ()
execCCall3 = do
    idx <- readUShort
    accu <- gets zamAccu
    asp <- gets zamAsp
    (arg1, asp1) <- case stackPop asp of
        Right x  -> return x
        Left err -> throwError $ StackError err
    (arg2, asp2) <- case stackPop asp1 of
        Right x  -> return x
        Left err -> throwError $ StackError err
    result <- lookupCPrim idx [accu, arg1, arg2]
    modify $ \s -> s { zamAccu = result, zamAsp = asp2 }
    traceEvent $ TEPrim $ "C_CALL3 " ++ show idx ++ " -> " ++ show result

-- C_CALL4: call C primitive with 4 arguments (accu + asp[0..2])
execCCall4 :: ZAM ()
execCCall4 = do
    idx <- readUShort
    accu <- gets zamAccu
    asp <- gets zamAsp
    (arg1, asp1) <- case stackPop asp of
        Right x  -> return x
        Left err -> throwError $ StackError err
    (arg2, asp2) <- case stackPop asp1 of
        Right x  -> return x
        Left err -> throwError $ StackError err
    (arg3, asp3) <- case stackPop asp2 of
        Right x  -> return x
        Left err -> throwError $ StackError err
    result <- lookupCPrim idx [accu, arg1, arg2, arg3]
    modify $ \s -> s { zamAccu = result, zamAsp = asp3 }
    traceEvent $ TEPrim $ "C_CALL4 " ++ show idx ++ " -> " ++ show result

-- C_CALL5: call C primitive with 5 arguments (accu + asp[0..3])
execCCall5 :: ZAM ()
execCCall5 = do
    idx <- readUShort
    accu <- gets zamAccu
    asp <- gets zamAsp
    (arg1, asp1) <- case stackPop asp of
        Right x  -> return x
        Left err -> throwError $ StackError err
    (arg2, asp2) <- case stackPop asp1 of
        Right x  -> return x
        Left err -> throwError $ StackError err
    (arg3, asp3) <- case stackPop asp2 of
        Right x  -> return x
        Left err -> throwError $ StackError err
    (arg4, asp4) <- case stackPop asp3 of
        Right x  -> return x
        Left err -> throwError $ StackError err
    result <- lookupCPrim idx [accu, arg1, arg2, arg3, arg4]
    modify $ \s -> s { zamAccu = result, zamAsp = asp4 }
    traceEvent $ TEPrim $ "C_CALL5 " ++ show idx ++ " -> " ++ show result

-- C_CALLN: call C primitive with N arguments (read from byte, then asp[0..n-1])
execCCallN :: ZAM ()
execCCallN = do
    n <- fromIntegral <$> readByte
    idx <- readUShort
    accu <- gets zamAccu
    asp <- gets zamAsp
    -- Pop n arguments from stack
    (args, asp') <- popNArgs n [accu] asp
    result <- lookupCPrim idx args
    modify $ \s -> s { zamAccu = result, zamAsp = asp' }
    traceEvent $ TEPrim $ "C_CALLN " ++ show n ++ " " ++ show idx ++ " -> " ++ show result

-- Helper to pop N arguments from stack
popNArgs :: Int -> [Value] -> Stack Value -> ZAM ([Value], Stack Value)
popNArgs 0 acc stack = return (reverse acc, stack)
popNArgs k acc stack = do
    (arg, stack') <- case stackPop stack of
        Right x  -> return x
        Left err -> throwError $ StackError err
    popNArgs (k-1) (arg : acc) stack'

-- ============================================================================
-- Stack Management
-- ============================================================================

checkAndResizeStacks :: ZAM ()
checkAndResizeStacks = do
    cfg <- gets zamConfig
    when (cfgCheckStacks cfg) $ do
        rsp <- gets zamRsp
        asp <- gets zamAsp
        
        -- Check return stack
        let threshold = 1024  -- Simplified threshold
        when (sPtr rsp < threshold) $ do
            let newSize = sHigh rsp * 2
            modify $ \s -> s { zamRsp = stackResize newSize (zamRsp s) }
            traceEvent $ TEStackResize "ret" (sHigh rsp) newSize
        
        -- Check arg stack
        when (sPtr asp < threshold) $ do
            let newSize = sHigh asp * 2
            modify $ \s -> s { zamAsp = stackResize newSize (zamAsp s) }
            traceEvent $ TEStackResize "arg" (sHigh asp) newSize

-- | Run until completion or error
runUntilStop :: ZAM ()
runUntilStop = do
    cfg <- gets zamConfig
    steps <- gets zamStepCount
    
    if steps >= cfgMaxSteps cfg
    then return ()  -- Stop at step limit
    else do
        pc <- gets zamPc
        code <- gets zamCode
        when (pc >= 0 && pc < BS.length code) $ do
            step
            runUntilStop

-- | Get final result
getResult :: ZAM Value
getResult = gets zamAccu
