{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE RecordWildCards #-}

module Emit
    ( emitZAM
    , writeExecutable
    ) where

import Control.Monad
import Control.Monad.Reader
import Control.Monad.State
import Data.Bits
import Debug.Trace
import Data.List (foldl', foldl')
import qualified Data.ByteString.Lazy as BSL
import qualified Data.ByteString as BS
import Data.Binary.Put
import qualified Data.Map as M
import Data.Map (Map)
import qualified Data.Vector as V
import Data.Word
import Numeric (showHex)

import ZAM

-- ============================================================================
-- Opcodes (from ref/cl75/src/compiler/opcodes.ml / runtime/instruct.h)
-- ============================================================================

constByte, constShort, getGlobal, setGlobal, cur, switch, branch, branchIf, branchIfNot,
  popBranchIfNot, branchIfNeqTag, branchIfEq, branchIfNeq, branchIfLt, branchIfGt,
  branchIfLe, branchIfGe, branchInterval, cCall1, cCall2, cCall3, cCall4, cCall5, cCallN,
  makeBlock, makeBlock1, makeBlock2, makeBlock3, makeBlock4, tagOf, access, acc0, acc1,
  acc2, acc3, acc4, acc5, atom, atom0, atom1, atom2, atom3, atom4, atom5, atom6, atom7,
  atom8, atom9, getField, getField0, getField1, getField2, getField3, setField, setField0,
  setField1, setField2, setField3, stop, checkSignals, apply, return_, appTerm, grab,
  let_, letRec1, dummy, update, endLet, endLet1, pushTrap, raise, popTrap, push, pop,
  pushMark, pushGetGlobalApply, pushGetGlobalAppTerm, boolNot, negInt, succInt, predInt,
  addInt, subInt, mulInt, divInt, modInt, andInt, orInt, xorInt, shiftLeftInt,
  shiftRightIntSigned, shiftRightIntUnsigned, eq, neq, ltInt, gtInt, leInt, geInt,
  incr, decr, floatOp, intOfFloat, eqFloat, neqFloat, ltFloat, gtFloat, leFloat, geFloat,
  stringLength, getStringChar, setStringChar, eqString, neqString, ltString, gtString,
  leString, geString, makeVector, vectLength, getVectItem, setVectItem, break :: Word8
-- Instruction opcodes - MUST match runtime/instruct.h
constByte = 0
constShort = 1
getGlobal = 2
setGlobal = 3
cur = 4
switch = 5
branch = 6
branchIf = 7
branchIfNot = 8
popBranchIfNot = 9
branchIfNeqTag = 10
branchIfEq = 11
branchIfNeq = 12
branchIfLt = 13
branchIfGt = 14
branchIfLe = 15
branchIfGe = 16
branchInterval = 17
cCall1 = 18
cCall2 = 19
cCall3 = 20
cCall4 = 21
cCall5 = 22
cCallN = 23
makeBlock = 24
makeBlock1 = 25
makeBlock2 = 26
makeBlock3 = 27
makeBlock4 = 28
tagOf = 29
access = 30
acc0 = 31
acc1 = 32
acc2 = 33
acc3 = 34
acc4 = 35
acc5 = 36
atom = 37
atom0 = 38
atom1 = 39
atom2 = 40
atom3 = 41
atom4 = 42
atom5 = 43
atom6 = 44
atom7 = 45
atom8 = 46
atom9 = 47
getField = 48
getField0 = 49
getField1 = 50
getField2 = 51
getField3 = 52
setField = 53
setField0 = 54
setField1 = 55
setField2 = 56
setField3 = 57
stop = 58
checkSignals = 59
apply = 60
return_ = 61
appTerm = 62
grab = 63
let_ = 64
letRec1 = 65
dummy = 66
update = 67
endLet = 68
endLet1 = 69
pushTrap = 70
raise = 71
popTrap = 72
push = 73
pop = 74
pushMark = 75
pushGetGlobalApply = 76
pushGetGlobalAppTerm = 77
boolNot = 78
negInt = 79
succInt = 80
predInt = 81
addInt = 82
subInt = 83
mulInt = 84
divInt = 85
modInt = 86
andInt = 87
orInt = 88
xorInt = 89
shiftLeftInt = 90
shiftRightIntSigned = 91
shiftRightIntUnsigned = 92
eq = 93
neq = 94
ltInt = 95
gtInt = 96
leInt = 97
geInt = 98
incr = 99
decr = 100
floatOp = 101
intOfFloat = 102
eqFloat = 103
neqFloat = 104
ltFloat = 105
gtFloat = 106
leFloat = 107
geFloat = 108
stringLength = 109
getStringChar = 110
setStringChar = 111
eqString = 112
neqString = 113
ltString = 114
gtString = 115
leString = 116
geString = 117
makeVector = 118
vectLength = 119
getVectItem = 120
setVectItem = 121
break = 122

floatOfInt, negFloat, addFloat, subFloat, mulFloat, divFloat :: Word8
floatOfInt = 0
negFloat = 1
addFloat = 2
subFloat = 3
mulFloat = 4
divFloat = 5

-- ============================================================================
-- Emitter state and monad
-- ============================================================================

type Position = Int
type LabelDef = Either Position [(Position, Position)]

data EmitState = EmitState
    { esBytes :: Map Int Word8
    , esPos :: Int
    , esLabels :: Map Label LabelDef
    }

type EmitM = ReaderT SlotMap (State EmitState)

data SlotKey = SlotGlobal QualifiedIdent | SlotLiteral StructConstant
    deriving (Eq, Ord, Show)

type SlotMap = Map SlotKey Int

emptyEmitState :: EmitState
emptyEmitState = EmitState M.empty 0 M.empty

out :: Word8 -> EmitM ()
out b = do
    s <- get
    let pos = esPos s
    put $! s { esBytes = M.insert pos b (esBytes s), esPos = pos + 1 }

outShort :: Int -> EmitM ()
outShort i = do
    out (fromIntegral i)
    out (fromIntegral (i `shiftR` 8))

patchShort :: Position -> Int -> EmitM ()
patchShort pos val = do
    s <- get
    put $! s { esBytes = M.insert pos (fromIntegral val)
                (M.insert (pos + 1) (fromIntegral (val `shiftR` 8)) (esBytes s))
             }

defineLabel :: Label -> EmitM ()
defineLabel lbl = modify $ \s ->
    let def = esPos s
        -- First patch any existing backpatches
        -- The offset is added to pc AFTER reading the 2-byte offset,
        -- so subtract 2 from the calculation
        sPatched = case M.lookup lbl (esLabels s) of
            Just (Right backpatches) ->
                let bytes' = foldl' (\bytes (pos, orig) -> 
                        let val = def - orig
                            bytes1 = M.insert pos (fromIntegral val) bytes
                            bytes2 = M.insert (pos + 1) (fromIntegral (val `shiftR` 8)) bytes1
                        in bytes2) (esBytes s) backpatches
                in s { esBytes = bytes' }
            _ -> s
        -- Then record the label definition
    in sPatched { esLabels = M.insert lbl (Left def) (esLabels sPatched) }

outLabel :: Label -> EmitM ()
outLabel lbl = do
    s <- get
    let pos = esPos s
    case M.lookup lbl (esLabels s) of
        Just (Left def) -> 
            -- Label already defined, emit the offset directly
            -- branch() adds offset directly to pc without skipping offset bytes first
            outShort (def - pos)
        _ -> 
            -- Label not defined yet, emit placeholder and record backpatch in one transaction
            modify $ \s' ->
                let backpatches = case M.lookup lbl (esLabels s') of
                        Just (Right ps) -> ps
                        _ -> []
                    -- Insert placeholder bytes
                    bytes' = M.insert pos 0 (esBytes s')
                    bytes'' = M.insert (pos + 1) 0 bytes'
                in s' { esBytes = bytes'', esPos = pos + 2,
                        esLabels = M.insert lbl (Right ((pos, pos) : backpatches)) (esLabels s') }

getGlobalSlot :: QualifiedIdent -> EmitM Int
getGlobalSlot q = do
    m <- ask
    case M.lookup (SlotGlobal q) m of
        Just i  -> return (1 + i)   -- slot 0 reserved for runtime
        Nothing -> error $ "Global slot not found: " ++ q

getLiteralSlot :: StructConstant -> EmitM Int
getLiteralSlot sc = do
    m <- ask
    case M.lookup (SlotLiteral sc) m of
        Just i  -> return (1 + i)
        Nothing -> error $ "Literal slot not found: " ++ show sc

getCodeBytes :: EmitState -> BS.ByteString
getCodeBytes s = BS.pack [M.findWithDefault 0 i (esBytes s) | i <- [0 .. esPos s - 1]]

-- ============================================================================
-- Helpers
-- ============================================================================

outIntConst :: Int -> EmitM ()
outIntConst i
    | i >= -1 && i <= 127 = do out constByte; out (fromIntegral (i * 2 + 1))
    | i >= -16384 && i <= 16383 = do out constShort; outShort (i * 2 + 1)
    | otherwise = do out getGlobal; slot <- getLiteralSlot (SCAtom (ACInt i)); outShort slot

emitTag :: ConstrTag -> EmitM ()
emitTag (ConstrRegular t _) = out (fromIntegral t)
emitTag (ConstrExtensible _ _) = error "Extensible tags not supported"

emitHeader :: (Int, ConstrTag) -> EmitM ()
emitHeader (n, tag) = do
    emitTag tag
    out (fromIntegral (n `shiftL` 2))
    out (fromIntegral (n `shiftR` 6))
    out (fromIntegral (n `shiftR` 14))

outBoolTest :: Word8 -> PrimTest -> EmitM ()
outBoolTest base tst = case tst of
    PTeq        -> out base
    PTNoteq     -> out (base + 1)
    PTLt        -> out (base + 2)
    PTGt        -> out (base + 3)
    PTLe        -> out (base + 4)
    PTGe        -> out (base + 5)
    PTNoteqImm _ -> error "outBoolTest: PTNoteqImm"

emitPrim :: Primitive -> EmitM ()
emitPrim p = case p of
    PDummy n        -> out dummy >> out (fromIntegral n)
    PUpdate         -> out update
    PField n
        | n >= 0 && n < 4 -> out (getField0 + fromIntegral n)
        | otherwise       -> out getField >> out (fromIntegral n)
    PSetField n
        | n >= 0 && n < 4 -> out (setField0 + fromIntegral n)
        | otherwise       -> out setField >> out (fromIntegral n)
    PAddFloat       -> out floatOp >> out addFloat
    PSubFloat       -> out floatOp >> out subFloat
    PMulFloat       -> out floatOp >> out mulFloat
    PDivFloat       -> out floatOp >> out divFloat
    PNegFloat       -> out floatOp >> out negFloat
    PFloatOfInt     -> out floatOp >> out floatOfInt
    PNot            -> out boolNot
    PTagOf          -> out tagOf
    PIncr           -> out incr
    PDecr           -> out decr
    PNegInt         -> out negInt
    PAddInt         -> out addInt
    PSubInt         -> out subInt
    PMulInt         -> out mulInt
    PDivInt         -> out divInt
    PModInt         -> out modInt
    PIntOfFloat     -> out intOfFloat
    PIntComp tst    -> outBoolTest eq tst
    PFloatComp tst  -> outBoolTest eqFloat tst
    PStringComp tst -> outBoolTest eqString tst
    _               -> error $ "Unsupported primitive in KPrim: " ++ show p

-- C primitive table: name -> index in runtime's cprim array
primitiveIndex :: String -> Int
primitiveIndex name = case name of
    "open_descriptor" -> 43
    "output_int" -> 48
    "output_char" -> 47
    "flush" -> 46
    "sys_open" -> 79
    "close_out" -> 52
    "sys_time" -> 83
    -- Math primitives (index range 100-119)
    "exp" -> 100
    "log" -> 101
    "sqrt" -> 102
    "pow" -> 103
    "sin" -> 104
    "cos" -> 105
    "tan" -> 106
    "log10" -> 118
    "abs_float" -> 117
    "int_of_float" -> 107
    "float_of_int" -> 108
    -- Array primitives
    "make_array" -> 200
    "array_get" -> 201
    "array_set" -> 202
    "array_length" -> 203
    _ -> error $ "Unknown primitive: " ++ name

emitCCall :: String -> Int -> EmitM ()
emitCCall name arity = do
    let idx = primitiveIndex name
    case arity of
        1 -> out cCall1 >> outShort idx
        2 -> out cCall2 >> outShort idx
        3 -> out cCall3 >> outShort idx
        4 -> out cCall4 >> outShort idx
        5 -> out cCall5 >> outShort idx
        _ -> out cCallN >> out (fromIntegral arity) >> outShort idx

emitQuote :: StructConstant -> EmitM ()
emitQuote sc = case sc of
    SCAtom (ACInt i)     -> outIntConst i
    SCAtom (ACChar c)    -> outIntConst (fromEnum c)
    SCBlock (ConstrRegular t _) []
        | t < 10         -> out (atom0 + fromIntegral t)
    SCBlock (ConstrRegular t _) []
                           -> out atom >> out (fromIntegral t)
    _                    -> do out getGlobal; slot <- getLiteralSlot sc; outShort slot

emitTest :: BoolTest -> Label -> EmitM ()
emitTest tst lbl = case tst of
    PeqTest -> out branchIfEq >> outLabel lbl
    PNoteqTest -> out branchIfNeq >> outLabel lbl
    PIntTest (PTNoteqImm x) -> do
        out push >> out push
        outIntConst (intOfAtom x)
        out eq >> out popBranchIfNot >> outLabel lbl
    PIntTest tst' -> outBoolTest branchIfEq tst' >> outLabel lbl
    PFloatTest (PTNoteqImm f) -> do
        out push >> out push
        out getGlobal >> getLiteralSlot (SCAtom f) >>= outShort
        out eqFloat >> out popBranchIfNot >> outLabel lbl
    PFloatTest tst' -> outBoolTest eqFloat tst' >> out branchIf >> outLabel lbl
    PStringTest (PTNoteqImm s) -> do
        out push >> out push
        out getGlobal >> getLiteralSlot (SCAtom s) >>= outShort
        out eqString >> out popBranchIfNot >> outLabel lbl
    PStringTest tst' -> outBoolTest eqString tst' >> out branchIf >> outLabel lbl
    PNoteqTagTest tag -> out branchIfNeqTag >> emitTag tag >> outLabel lbl

emitBranchInterval :: Int -> Int -> Label -> Label -> EmitM ()
emitBranchInterval low high lblLow lblHigh = do
    out push
    outIntConst low
    out push
    when (low /= high) (outIntConst high)
    out branchInterval
    outLabel lblLow
    outLabel lblHigh

emitSwitch :: V.Vector Label -> EmitM ()
emitSwitch tbl = do
    out switch
    out (fromIntegral (V.length tbl))
    -- For switch, all offsets are relative to the start of the jump table
    orig <- gets esPos
    -- First, emit placeholders for all entries
    mapM_ (\_ -> outShort 0) [0 .. V.length tbl - 1]
    -- Then record backpatches for all labels  
    modify $ \s ->
        let recordBackpatch (idx, s') lbl =
                let pos = orig + idx * 2
                    backpatches = case M.lookup lbl (esLabels s') of
                        Just (Right ps) -> ps
                        _ -> []
                in (idx + 1, s' { esLabels = M.insert lbl (Right ((pos, orig) : backpatches)) (esLabels s') })
        in snd $ V.foldl' recordBackpatch (0, s) tbl

emitInstrs :: Code -> EmitM ()
emitInstrs [] = return ()
emitInstrs code = case code of
    (KQuote sc : rest) -> emitQuote sc >> emitInstrs rest
    (KGetGlobal q : rest) -> out getGlobal >> getGlobalSlot q >>= outShort >> emitInstrs rest
    (KSetGlobal q : rest) -> out setGlobal >> getGlobalSlot q >>= outShort >> emitInstrs rest
    (KAccess n : rest)
        | n >= 0 && n < 6 -> out (acc0 + fromIntegral n) >> emitInstrs rest
        | otherwise       -> out access >> out (fromIntegral n) >> emitInstrs rest
    (KGrab : rest) -> out grab >> emitInstrs rest
    (KPush : rest) -> out push >> emitInstrs rest
    (KPushMark : rest) -> out pushMark >> emitInstrs rest
    (KLet : rest) -> out let_ >> emitInstrs rest
    (KEndLet n : KEndLet p : rest) -> emitInstrs (KEndLet (n + p) : rest)
    (KEndLet 1 : rest) -> out endLet1 >> emitInstrs rest
    (KEndLet n : rest) -> out endLet >> out (fromIntegral n) >> emitInstrs rest
    (KApply : rest) -> out apply >> emitInstrs rest
    (KTermApply : rest) -> out appTerm >> emitInstrs rest
    (KCheckSignals : rest) -> out checkSignals >> emitInstrs rest
    (KReturn : rest) -> out return_ >> emitInstrs rest
    (KClosure lbl : rest) -> out cur >> outLabel lbl >> emitInstrs rest
    (KLetRec1 lbl : rest) -> out letRec1 >> outLabel lbl >> emitInstrs rest
    (KMakeBlock tag n : rest) -> emitMakeBlock tag n >> emitInstrs rest
    (KPrim p : rest) -> emitPrim p >> emitInstrs rest
    (KCCall name arity : rest) -> emitCCall name arity >> emitInstrs rest
    (KPushTrap lbl : rest) -> out pushTrap >> outLabel lbl >> emitInstrs rest
    (KPopTrap : rest) -> out popTrap >> emitInstrs rest
    (KLabel lbl : rest) -> defineLabel lbl >> emitInstrs rest
    (KBranch lbl : rest) -> out branch >> outLabel lbl >> emitInstrs rest
    (KBranchIf lbl : rest) -> out branchIf >> outLabel lbl >> emitInstrs rest
    (KBranchIfNot lbl : rest) -> out branchIfNot >> outLabel lbl >> emitInstrs rest
    (KStrictBranchIf lbl : rest) -> out branchIf >> outLabel lbl >> emitInstrs rest
    (KStrictBranchIfNot lbl : rest) -> out branchIfNot >> outLabel lbl >> emitInstrs rest
    (KTest tst lbl : rest) -> emitTest tst lbl >> emitInstrs rest
    (KBranchInterval low high lblLow lblHigh : rest) ->
        emitBranchInterval low high lblLow lblHigh >> emitInstrs rest
    (KSwitch tbl : rest) -> emitSwitch tbl >> emitInstrs rest
    (KEvent _ : rest) -> emitInstrs rest
    -- Peephole optimizations
    (KPush : KGetGlobal q : KApply : rest) ->
        out pushGetGlobalApply >> getGlobalSlot q >>= outShort >> emitInstrs rest
    (KPush : KGetGlobal q : KTermApply : rest) ->
        out pushGetGlobalAppTerm >> getGlobalSlot q >>= outShort >> emitInstrs rest
    (instr : _) -> error $ "emitInstrs: unsupported instruction " ++ show instr
  where
    emitMakeBlock tag n
        | n <= 0    = error "emitMakeBlock: n <= 0"
        | n < 5     = out (fromIntegral (makeBlock1 + fromIntegral n - 1)) >> emitTag tag
        | otherwise = out makeBlock >> emitHeader (n, tag)

emitPhrase :: ZAMPhrase -> EmitM ()
emitPhrase phr = case phr of
    ZAMPhrase { kphFcts = [] } -> emitInstrs (kphInit phr)
    ZAMPhrase { kphRec = False } -> do
        -- Branch over functions to init code (standard layout)
        emitInstrs [KBranch 0]
        emitInstrs (kphFcts phr)
        defineLabel 0
        emitInstrs (kphInit phr)
    ZAMPhrase { kphRec = True } -> do
        emitInstrs (kphInit phr)
        emitInstrs [KBranch 0]
        emitInstrs (kphFcts phr)
        defineLabel 0

emitPhraseWithStop :: ZAMPhrase -> EmitM ()
emitPhraseWithStop phr = emitPhrase phr >> out stop

-- ============================================================================
-- Slot collection
-- ============================================================================

canInline :: StructConstant -> Bool
canInline (SCAtom (ACInt i))     = i >= -1 && i <= 127
canInline (SCAtom (ACChar c))    = fromEnum c >= -1 && fromEnum c <= 127
canInline (SCBlock (ConstrRegular t _) []) = t < 10
canInline _                      = False

collectSlots :: Code -> SlotMap
collectSlots code = go code M.empty
  where
    go [] m = m
    go (instr : rest) m = case instr of
        KGetGlobal q -> go rest (insertSlot (SlotGlobal q) m)
        KSetGlobal q -> go rest (insertSlot (SlotGlobal q) m)
        KQuote sc | canInline sc -> go rest m
                  | otherwise    -> go rest (insertSlot (SlotLiteral sc) m)
        _ -> go rest m

    insertSlot k mp = case M.lookup k mp of
        Just _  -> mp
        Nothing -> M.insert k (M.size mp) mp

-- ============================================================================
-- Global data serialization (fast extern format, 64-bit little-endian)
-- ============================================================================

data Value
    = VInt Int
    | VAtom Int
    | VBlock Int [Value]
    deriving (Eq, Ord, Show)

type BlockId = Int

structConstantToValue :: StructConstant -> Value
structConstantToValue sc = case sc of
    SCAtom (ACInt i)     -> VInt i
    SCAtom (ACChar c)    -> VInt (fromEnum c)
    SCAtom (ACFloat _)   -> error "Float literals not supported in global data"
    SCAtom (ACString _)  -> error "String literals not supported in global data"
    SCBlock (ConstrRegular t _) fields -> VBlock t (map structConstantToValue fields)
    SCBlock (ConstrExtensible _ _) _   -> error "Extensible tags not supported"

collectBlocks :: Value -> (Map Value BlockId, [Value])
collectBlocks root = snd $ runState (go root) (M.empty, [])
  where
    go v = case v of
        VBlock _ fields -> do
            (mp, order) <- get
            if M.member v mp
                then return ()
                else do
                    let bid = M.size mp
                    put (M.insert v bid mp, v : order)
                    mapM_ go fields
        _ -> return ()

computeOffsets :: Map Value BlockId -> [Value] -> Map BlockId Int
computeOffsets blockMap blocks = snd $ foldl' f (0, M.empty) blocks
  where
    f (off, mp) v = case v of
        VBlock _ fields ->
            let Just bid = M.lookup v blockMap
                sz = 1 + length fields
            in (off + sz * 8, M.insert bid off mp)
        _ -> (off, mp)

generateWords :: Map Value BlockId -> Map BlockId Int -> [Value] -> [Word64]
generateWords blockMap offsets blocks = concatMap genBlock blocks
  where
    genBlock v = case v of
        VBlock tag fields ->
            let Just _ = M.lookup v blockMap
                header = (fromIntegral (length fields) :: Word64) `shiftL` 10
                         .|. fromIntegral tag
            in header : map genField fields
        _ -> []
    genField v = case v of
        VInt i  -> fromIntegral ((i `shiftL` 1) .|. 1)
        VAtom t -> fromIntegral ((t `shiftL` 2) .|. 2)
        VBlock _ _ ->
            let Just bid = M.lookup v blockMap
                Just off = M.lookup bid offsets
            in fromIntegral off

serializeValue :: Value -> BS.ByteString
serializeValue root = BSL.toStrict $ runPut $ do
    putWord32be magic
    putWord32be (fromIntegral whsize)
    if whsize == 0
        then putWord32be (fromIntegral rootWord)
        else mapM_ putWord64le words
  where
    magic = 0x8495A6BC   -- Little_endian_64_magic_number
    (blockMap, blockList) = collectBlocks root
    offsets = computeOffsets blockMap blockList
    words = generateWords blockMap offsets blockList
    whsize = length words
    rootWord = case root of
        VInt i  -> fromIntegral ((i `shiftL` 1) .|. 1) :: Word64
        VAtom t -> fromIntegral ((t `shiftL` 2) .|. 2)
        VBlock _ _ ->
            let Just bid = M.lookup root blockMap
                Just off = M.lookup bid offsets
            in fromIntegral off

-- Hardcoded global data serialization for a block with 1 field (Val_long 0)
serializeGlobalData :: BS.ByteString
serializeGlobalData = BS.pack
    [ 0x84, 0x95, 0xa6, 0xbc, 0x00, 0x00, 0x00, 0x02
    , 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    , 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    ]

-- ============================================================================
-- Top-level emit
-- ============================================================================

emitZAM :: ZAMPhrase -> (BS.ByteString, BS.ByteString)
emitZAM phr = (getCodeBytes finalState, dataBytes)
  where
    -- Match the order used in emitPhrase: for kphRec=False, functions come before init
    code = if kphRec phr then kphInit phr ++ kphFcts phr else kphFcts phr ++ kphInit phr
    slotMap = collectSlots code
    -- For now, use hardcoded global data (block with 1 field = 0)
    -- TODO: properly serialize literals and globals when needed
    dataBytes = serializeGlobalData
    (_, finalState) = runState (runReaderT (emitPhraseWithStop phr) slotMap) emptyEmitState

-- ============================================================================
-- Write executable file
-- ============================================================================

writeExecutable :: FilePath -> BS.ByteString -> BS.ByteString -> IO ()
writeExecutable path code data_ = BS.writeFile path bytes
  where
    codeSize   = fromIntegral (BS.length code)   :: Word32
    dataSize   = fromIntegral (BS.length data_)  :: Word32
    symbolSize = 0 :: Word32
    debugSize  = 0 :: Word32
    magic      = 0x434c3037 :: Word32
    trailer    = BSL.toStrict $ runPut $ do
        putWord32be codeSize
        putWord32be dataSize
        putWord32be symbolSize
        putWord32be debugSize
        putWord32be magic
    bytes = code <> data_ <> trailer
