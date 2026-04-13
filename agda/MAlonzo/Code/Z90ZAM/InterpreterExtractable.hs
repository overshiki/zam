{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE EmptyCase #-}
{-# LANGUAGE EmptyDataDecls #-}
{-# LANGUAGE ExistentialQuantification #-}
{-# LANGUAGE NoMonomorphismRestriction #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

{-# OPTIONS_GHC -Wno-overlapping-patterns #-}

module MAlonzo.Code.Z90ZAM.InterpreterExtractable where

import MAlonzo.RTE (coe, erased, AgdaAny, addInt, subInt, mulInt,
                    quotInt, remInt, geqInt, ltInt, eqInt, add64, sub64, mul64, quot64,
                    rem64, lt64, eq64, word64FromNat, word64ToNat)
import qualified MAlonzo.RTE
import qualified Data.Text
import qualified MAlonzo.Code.Agda.Builtin.Bool
import qualified MAlonzo.Code.Agda.Builtin.Int
import qualified MAlonzo.Code.Agda.Builtin.List
import qualified MAlonzo.Code.Agda.Builtin.Maybe
import qualified MAlonzo.Code.Agda.Builtin.Nat
import qualified MAlonzo.Code.Agda.Builtin.String
import qualified MAlonzo.Code.Agda.Builtin.Word
import qualified MAlonzo.Code.Foreign.Haskell.Either
import qualified MAlonzo.Code.Foreign.Haskell.Pair
import qualified MAlonzo.Code.Z90ZAM.Values

import qualified Data.Word
import qualified Data.Int
import qualified Data.Bits
import Data.Maybe (Maybe(..))
import qualified Data.Text
-- Types from ZAM.Values
import MAlonzo.Code.Z90ZAM.Values (Value(..), Addr(..), Block(..), Header(..), Closure(..), Color(..))

-- Error types
data StackError = StackUnderflow | StackOverflow | InvalidOffset
  deriving (Show)

data Error =
    InvalidOpcode Data.Word.Word8
  | StackErr StackError
  | HeapErr Data.Text.Text
  | InvalidPC Integer
  | StepLimit
  | NotImplemented Data.Text.Text
  deriving (Show)

-- Frame types
data ReturnFrame = ReturnFrame {
  rfPc :: Int,
  rfEnv :: [Value],
  rfCacheSize :: Integer
} deriving (Show)

data TrapFrame = TrapFrame {
  tfPc :: Integer,
  tfEnv :: [Value],
  tfCacheSize :: Integer,
  tfAsp :: Integer,
  tfTp :: Integer
} deriving (Show)

data Frame = FReturn ReturnFrame | FTrap TrapFrame
  deriving (Show)

-- State record
data State = State {
  zamPc :: Int,
  zamAccu :: Value,
  zamAsp :: [Value],
  zamRsp :: [Frame],
  zamEnv :: [Value],
  zamCacheSize :: Integer,
  zamTp :: Maybe Integer,
  zamHeap :: [(Addr, Block)],
  zamGlobals :: [Value],
  zamCode :: [Data.Word.Word8],
  zamStepCount :: Integer
}
  deriving (Show)

-- Smart constructor for initial state
initialState' :: [Data.Word.Word8] -> State
initialState' code = State {
  zamPc = 0,
  zamAccu = Value 1,
  zamAsp = [],
  zamRsp = [],
  zamEnv = [],
  zamCacheSize = 0,
  zamTp = Nothing,
  zamHeap = [],
  zamGlobals = replicate 32 (Value 1),
  zamCode = code,
  zamStepCount = 0
}

-- Helper: fetch a byte from code
hsFetchByte :: State -> Maybe (Data.Word.Word8, State)
hsFetchByte s =
  let pc = zamPc s; code = zamCode s
  in if pc >= 0 && pc < length code
     then Just (code !! pc, s { zamPc = pc + 1 })
     else Nothing

-- Helper: fetch a short from code
hsFetchShort :: State -> Maybe (Integer, State)
hsFetchShort s =
  let pc = zamPc s; code = zamCode s
  in if pc >= 0 && pc + 1 < length code
     then let lo = fromIntegral (code !! pc); hi = fromIntegral (code !! (pc + 1))
          in Just (lo + (hi * 256), s { zamPc = pc + 2 })
     else Nothing

-- Helper: get environment value
hsGetEnvValue :: Integer -> [Value] -> Maybe Value
hsGetEnvValue n env = let n' = fromIntegral n; len = length env in if n' >= 0 && n' < len then Just (env !! n') else Nothing

-- Helper: value conversions (for arithmetic)
hsLongVal :: Value -> Data.Int.Int64
hsLongVal (Value w) = fromIntegral (w `Data.Bits.shiftR` 1)

hsValLong :: Data.Int.Int64 -> Value
hsValLong n = Value (fromIntegral (n `Data.Bits.shiftL` 1) Data.Bits..|. 1)

-- Helper: raw value
hsRaw :: Value -> Data.Word.Word64
hsRaw (Value w) = w

-- Helper: check if value is a MARK
hsIsMark :: Value -> Bool
hsIsMark (Value w) = w == 0

-- Instruction implementations
hsExecConstByte :: State -> Either Error State
hsExecConstByte s = case hsFetchByte s of { Nothing -> Left (HeapErr "fetchByte failed"); Just (b, s') -> Right (s' { zamAccu = Value (fromIntegral b) }) }

hsExecConstShort :: State -> Either Error State
hsExecConstShort s = case hsFetchShort s of { Nothing -> Left (HeapErr "fetchShort failed"); Just (w, s') -> Right (s' { zamAccu = Value (fromIntegral w) }) }

hsExecAccess :: Integer -> State -> Either Error State
hsExecAccess n s = case hsGetEnvValue n (zamEnv s) of { Nothing -> Left (HeapErr "env index out of bounds"); Just v -> Right (s { zamAccu = v }) }

hsExecAcc0 :: State -> Either Error State
hsExecAcc0 s = hsExecAccess 0 s

hsExecAcc1 :: State -> Either Error State
hsExecAcc1 s = hsExecAccess 1 s

hsExecAcc2 :: State -> Either Error State
hsExecAcc2 s = hsExecAccess 2 s

hsExecAcc3 :: State -> Either Error State
hsExecAcc3 s = hsExecAccess 3 s

hsExecAcc4 :: State -> Either Error State
hsExecAcc4 s = hsExecAccess 4 s

hsExecAcc5 :: State -> Either Error State
hsExecAcc5 s = hsExecAccess 5 s

hsExecPush :: State -> Either Error State
hsExecPush s = Right (s { zamAsp = zamAccu s : zamAsp s })

hsExecPushMark :: State -> Either Error State
hsExecPushMark s = Right (s { zamAsp = Value 0 : zamAsp s, zamTp = Just (fromIntegral (length (zamAsp s)) + 1) })

hsExecLet :: State -> Either Error State
hsExecLet s = case zamAsp s of { [] -> Left (StackErr StackUnderflow); (v:asp') -> Right (s { zamEnv = v : zamEnv s, zamCacheSize = zamCacheSize s + 1, zamAsp = asp' }) }

hsExecEndLet :: Integer -> State -> Either Error State
hsExecEndLet n s = let n' = fromIntegral n in Right (s { zamEnv = drop n' (zamEnv s), zamCacheSize = max 0 (zamCacheSize s - n') })

hsExecApply :: State -> Either Error State
hsExecApply s = case zamAsp s of { (arg:asp') -> Right (s { zamPc = 0, zamEnv = arg : [], zamCacheSize = 1, zamRsp = FReturn (ReturnFrame (zamPc s) (zamEnv s) (zamCacheSize s)) : zamRsp s, zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }

hsExecAppTerm :: State -> Either Error State
hsExecAppTerm s = case zamAsp s of { (arg:asp') -> Right (s { zamPc = 0, zamEnv = arg : [], zamCacheSize = 1, zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }

hsExecReturn :: State -> Either Error State
hsExecReturn s = case zamRsp s of { (FReturn rf : rsp') -> Right (s { zamPc = rfPc rf, zamEnv = rfEnv rf, zamCacheSize = rfCacheSize rf, zamRsp = rsp' }); _ -> Left (StackErr StackUnderflow) }

hsExecGrab :: State -> Either Error State
hsExecGrab s = case zamAsp s of { [] -> Right s; (v:_) | hsIsMark v -> Right s; (arg:asp') -> Right (s { zamAsp = asp', zamEnv = arg : zamEnv s, zamCacheSize = zamCacheSize s + 1 }) }

hsExecStop :: State -> Either Error State
hsExecStop s = Right s

hsExecAddInt :: State -> Either Error State
hsExecAddInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = hsValLong (hsLongVal (zamAccu s) + hsLongVal y), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }

hsExecSubInt :: State -> Either Error State
hsExecSubInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = hsValLong (hsLongVal (zamAccu s) - hsLongVal y), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }

hsExecMulInt :: State -> Either Error State
hsExecMulInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = hsValLong (hsLongVal (zamAccu s) * hsLongVal y), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }

hsExecEq :: State -> Either Error State
hsExecEq s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = (if hsRaw (zamAccu s) == hsRaw y then hsValLong 1 else hsValLong 0), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }

hsExecLtInt :: State -> Either Error State
hsExecLtInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = (if hsLongVal (zamAccu s) < hsLongVal y then hsValLong 1 else hsValLong 0), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }

hsExecGtInt :: State -> Either Error State
hsExecGtInt s = case zamAsp s of { (y:asp') -> Right (s { zamAccu = (if hsLongVal (zamAccu s) > hsLongVal y then hsValLong 1 else hsValLong 0), zamAsp = asp' }); [] -> Left (StackErr StackUnderflow) }

-- Main dispatcher
hsExecute :: Data.Word.Word8 -> State -> Either Error State
hsExecute op s = case op of {
  0   -> hsExecConstByte s;
  1   -> hsExecConstShort s;
  31  -> hsExecAcc0 s;
  32  -> hsExecAcc1 s;
  33  -> hsExecAcc2 s;
  34  -> hsExecAcc3 s;
  35  -> hsExecAcc4 s;
  36  -> hsExecAcc5 s;
  73  -> hsExecPush s;
  75  -> hsExecPushMark s;
  64  -> hsExecLet s;
  68  -> hsExecEndLet 1 s;
  69  -> hsExecEndLet 1 s;
  60  -> hsExecApply s;
  62  -> hsExecAppTerm s;
  61  -> hsExecReturn s;
  63  -> hsExecGrab s;
  82  -> hsExecAddInt s;
  83  -> hsExecSubInt s;
  84  -> hsExecMulInt s;
  93  -> hsExecEq s;
  95  -> hsExecLtInt s;
  96  -> hsExecGtInt s;
  58  -> hsExecStop s;
  _   -> Left (InvalidOpcode op) }

-- Step function
hsStep :: State -> Either Error State
hsStep s = case hsFetchByte s of { Nothing -> Left (HeapErr "step: fetchByte failed"); Just (op, s') -> hsExecute op s' }

-- Run with fuel
hsRunWithFuel :: Integer -> State -> Either Error State
hsRunWithFuel fuel s = let go 0 _ = Left StepLimit; go n s' = case hsStep s' of { Left e -> Left e; Right s'' -> go (n - 1) s'' } in go fuel s
-- ZAM.InterpreterExtractable.Heap
type T_Heap_4 = [(Addr, Block)]
d_Heap_4
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.Heap"
-- ZAM.InterpreterExtractable.emptyHeap
d_emptyHeap_6 :: T_Heap_4
d_emptyHeap_6 = []
-- ZAM.InterpreterExtractable.State
type T_State_8 = State
d_State_8
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.State"
-- ZAM.InterpreterExtractable.Frame
type T_Frame_10 = Frame
d_Frame_10
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.Frame"
-- ZAM.InterpreterExtractable.ReturnFrame
type T_ReturnFrame_12 = ReturnFrame
d_ReturnFrame_12
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.ReturnFrame"
-- ZAM.InterpreterExtractable.TrapFrame
type T_TrapFrame_14 = TrapFrame
d_TrapFrame_14
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.TrapFrame"
-- ZAM.InterpreterExtractable.FReturn
d_FReturn_16
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.FReturn"
-- ZAM.InterpreterExtractable.FTrap
d_FTrap_18
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.FTrap"
-- ZAM.InterpreterExtractable.ArgStack
type T_ArgStack_20 = [Value]
d_ArgStack_20
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.ArgStack"
-- ZAM.InterpreterExtractable.RetStack
type T_RetStack_22 = [Frame]
d_RetStack_22
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.RetStack"
-- ZAM.InterpreterExtractable.Bytecode
type T_Bytecode_24 = [Data.Word.Word8]
d_Bytecode_24
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.Bytecode"
-- ZAM.InterpreterExtractable.Word8
type T_Word8_26 = Data.Word.Word8
d_Word8_26
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.Word8"
-- ZAM.InterpreterExtractable.CodeAddr
type T_CodeAddr_28 = Int
d_CodeAddr_28
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.CodeAddr"
-- ZAM.InterpreterExtractable.Error
type T_Error_30 = Error
d_Error_30
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.Error"
-- ZAM.InterpreterExtractable.StackError
type T_StackError_32 = StackError
d_StackError_32
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.StackError"
-- ZAM.InterpreterExtractable.Result
d_Result_34 :: () -> ()
d_Result_34 = erased
-- ZAM.InterpreterExtractable.getPc
d_getPc_46 :: T_State_8 -> T_CodeAddr_28
d_getPc_46 = zamPc
-- ZAM.InterpreterExtractable.getAccu
d_getAccu_48 :: T_State_8 -> MAlonzo.Code.Z90ZAM.Values.T_Value_18
d_getAccu_48 = zamAccu
-- ZAM.InterpreterExtractable.getAsp
d_getAsp_50 :: T_State_8 -> T_ArgStack_20
d_getAsp_50 = zamAsp
-- ZAM.InterpreterExtractable.getRsp
d_getRsp_52 :: T_State_8 -> T_RetStack_22
d_getRsp_52 = zamRsp
-- ZAM.InterpreterExtractable.getEnv
d_getEnv_54 ::
  T_State_8 ->
  MAlonzo.Code.Agda.Builtin.List.T_List_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18
d_getEnv_54 = zamEnv
-- ZAM.InterpreterExtractable.getCacheSize
d_getCacheSize_56 :: T_State_8 -> Integer
d_getCacheSize_56 = zamCacheSize
-- ZAM.InterpreterExtractable.getTp
d_getTp_58 ::
  T_State_8 -> MAlonzo.Code.Agda.Builtin.Maybe.T_Maybe_10 () Integer
d_getTp_58 = zamTp
-- ZAM.InterpreterExtractable.getHeap
d_getHeap_60 :: T_State_8 -> T_Heap_4
d_getHeap_60 = zamHeap
-- ZAM.InterpreterExtractable.getGlobals
d_getGlobals_62 ::
  T_State_8 ->
  MAlonzo.Code.Agda.Builtin.List.T_List_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18
d_getGlobals_62 = zamGlobals
-- ZAM.InterpreterExtractable.getCode
d_getCode_64 :: T_State_8 -> T_Bytecode_24
d_getCode_64 = zamCode
-- ZAM.InterpreterExtractable.getStepCount
d_getStepCount_66 :: T_State_8 -> Integer
d_getStepCount_66 = zamStepCount
-- ZAM.InterpreterExtractable.setPc
d_setPc_68 :: T_CodeAddr_28 -> T_State_8 -> T_State_8
d_setPc_68 = \pc s -> s { zamPc = pc }
-- ZAM.InterpreterExtractable.setAccu
d_setAccu_70 ::
  MAlonzo.Code.Z90ZAM.Values.T_Value_18 -> T_State_8 -> T_State_8
d_setAccu_70 = \v s -> s { zamAccu = v }
-- ZAM.InterpreterExtractable.setAsp
d_setAsp_72 :: T_ArgStack_20 -> T_State_8 -> T_State_8
d_setAsp_72 = \xs s -> s { zamAsp = xs }
-- ZAM.InterpreterExtractable.setRsp
d_setRsp_74 :: T_RetStack_22 -> T_State_8 -> T_State_8
d_setRsp_74 = \xs s -> s { zamRsp = xs }
-- ZAM.InterpreterExtractable.setEnv
d_setEnv_76 ::
  MAlonzo.Code.Agda.Builtin.List.T_List_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18 ->
  T_State_8 -> T_State_8
d_setEnv_76 = \env s -> s { zamEnv = env }
-- ZAM.InterpreterExtractable.setCacheSize
d_setCacheSize_78 :: Integer -> T_State_8 -> T_State_8
d_setCacheSize_78 = \n s -> s { zamCacheSize = n }
-- ZAM.InterpreterExtractable.setTp
d_setTp_80 ::
  MAlonzo.Code.Agda.Builtin.Maybe.T_Maybe_10 () Integer ->
  T_State_8 -> T_State_8
d_setTp_80 = \tp s -> s { zamTp = tp }
-- ZAM.InterpreterExtractable.setHeap
d_setHeap_82 :: T_Heap_4 -> T_State_8 -> T_State_8
d_setHeap_82 = \h s -> s { zamHeap = h }
-- ZAM.InterpreterExtractable.setGlobals
d_setGlobals_84 ::
  MAlonzo.Code.Agda.Builtin.List.T_List_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18 ->
  T_State_8 -> T_State_8
d_setGlobals_84 = \gs s -> s { zamGlobals = gs }
-- ZAM.InterpreterExtractable.setStepCount
d_setStepCount_86 :: Integer -> T_State_8 -> T_State_8
d_setStepCount_86 = \n s -> s { zamStepCount = n }
-- ZAM.InterpreterExtractable.initialState
d_initialState_88 :: T_Bytecode_24 -> T_State_8
d_initialState_88 = initialState'
-- ZAM.InterpreterExtractable.pushArg
d_pushArg_90
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.InterpreterExtractable.pushArg"
-- ZAM.InterpreterExtractable.popArg
d_popArg_92 ::
  T_ArgStack_20 ->
  MAlonzo.Code.Agda.Builtin.Maybe.T_Maybe_10
    ()
    (MAlonzo.Code.Foreign.Haskell.Pair.T_Pair_22
       () () MAlonzo.Code.Z90ZAM.Values.T_Value_18 T_ArgStack_20)
d_popArg_92
  = \xs -> case xs of { (x:xs') -> Just (x, xs'); [] -> Nothing }
-- ZAM.InterpreterExtractable.peekArg
d_peekArg_94 ::
  Integer ->
  T_ArgStack_20 ->
  MAlonzo.Code.Agda.Builtin.Maybe.T_Maybe_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18
d_peekArg_94
  = \n xs -> let n' = fromIntegral n; len = length xs in if n' >= 0 && n' < len then Just (xs !! n') else Nothing
-- ZAM.InterpreterExtractable.pushRet
d_pushRet_96 :: T_Frame_10 -> T_RetStack_22 -> T_RetStack_22
d_pushRet_96 = (:)
-- ZAM.InterpreterExtractable.popRet
d_popRet_98 ::
  T_RetStack_22 ->
  MAlonzo.Code.Agda.Builtin.Maybe.T_Maybe_10
    ()
    (MAlonzo.Code.Foreign.Haskell.Pair.T_Pair_22
       () () T_Frame_10 T_RetStack_22)
d_popRet_98
  = \xs -> case xs of { (x:xs') -> Just (x, xs'); [] -> Nothing }
-- ZAM.InterpreterExtractable.argStackToList
d_argStackToList_100 ::
  T_ArgStack_20 ->
  MAlonzo.Code.Agda.Builtin.List.T_List_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18
d_argStackToList_100 = id
-- ZAM.InterpreterExtractable.listToArgStack
d_listToArgStack_102 ::
  MAlonzo.Code.Agda.Builtin.List.T_List_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18 ->
  T_ArgStack_20
d_listToArgStack_102 = id
-- ZAM.InterpreterExtractable.fetchByte'
d_fetchByte''_104 ::
  T_State_8 ->
  MAlonzo.Code.Agda.Builtin.Maybe.T_Maybe_10
    ()
    (MAlonzo.Code.Foreign.Haskell.Pair.T_Pair_22
       () () T_Word8_26 T_State_8)
d_fetchByte''_104 = hsFetchByte
-- ZAM.InterpreterExtractable.fetchShort'
d_fetchShort''_106 ::
  T_State_8 ->
  MAlonzo.Code.Agda.Builtin.Maybe.T_Maybe_10
    ()
    (MAlonzo.Code.Foreign.Haskell.Pair.T_Pair_22
       () () Integer T_State_8)
d_fetchShort''_106 = hsFetchShort
-- ZAM.InterpreterExtractable.stackUnderflowError
d_stackUnderflowError_108 :: T_Error_30
d_stackUnderflowError_108 = StackErr StackUnderflow
-- ZAM.InterpreterExtractable.heapError
d_heapError_110 ::
  MAlonzo.Code.Agda.Builtin.String.T_String_6 -> T_Error_30
d_heapError_110 = HeapErr
-- ZAM.InterpreterExtractable.invalidOpcodeError
d_invalidOpcodeError_112 :: T_Word8_26 -> T_Error_30
d_invalidOpcodeError_112 = InvalidOpcode
-- ZAM.InterpreterExtractable.stepLimitError
d_stepLimitError_114 :: T_Error_30
d_stepLimitError_114 = StepLimit
-- ZAM.InterpreterExtractable.word64FromByte
d_word64FromByte_116 ::
  T_Word8_26 -> MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_word64FromByte_116 = fromIntegral
-- ZAM.InterpreterExtractable.word64Fromℤ
d_word64Fromℤ_118 ::
  Integer -> MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_word64Fromℤ_118 = fromIntegral
-- ZAM.InterpreterExtractable._+ℤ_
d__'43'ℤ__120 :: Integer -> Integer -> Integer
d__'43'ℤ__120 = (+)
-- ZAM.InterpreterExtractable._-ℤ_
d__'45'ℤ__122 :: Integer -> Integer -> Integer
d__'45'ℤ__122 = (-)
-- ZAM.InterpreterExtractable._*ℤ_
d__'42'ℤ__124 :: Integer -> Integer -> Integer
d__'42'ℤ__124 = (*)
-- ZAM.InterpreterExtractable._==ℤ_
d__'61''61'ℤ__126 :: Integer -> Integer -> Bool
d__'61''61'ℤ__126 = (==)
-- ZAM.InterpreterExtractable._<ℤ_
d__'60'ℤ__128 :: Integer -> Integer -> Bool
d__'60'ℤ__128 = (<)
-- ZAM.InterpreterExtractable._>ℤ_
d__'62'ℤ__130 :: Integer -> Integer -> Bool
d__'62'ℤ__130 = (>)
-- ZAM.InterpreterExtractable.isMarkValue
d_isMarkValue_132 :: MAlonzo.Code.Z90ZAM.Values.T_Value_18 -> Bool
d_isMarkValue_132 = hsIsMark
-- ZAM.InterpreterExtractable.rfPc'
d_rfPc''_134 :: T_ReturnFrame_12 -> T_CodeAddr_28
d_rfPc''_134 = rfPc
-- ZAM.InterpreterExtractable.rfEnv'
d_rfEnv''_136 ::
  T_ReturnFrame_12 ->
  MAlonzo.Code.Agda.Builtin.List.T_List_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18
d_rfEnv''_136 = rfEnv
-- ZAM.InterpreterExtractable.rfCacheSize'
d_rfCacheSize''_138 :: T_ReturnFrame_12 -> Integer
d_rfCacheSize''_138 = rfCacheSize
-- ZAM.InterpreterExtractable.mkReturnFrame'
d_mkReturnFrame''_140 ::
  T_CodeAddr_28 ->
  MAlonzo.Code.Agda.Builtin.List.T_List_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18 ->
  Integer -> T_ReturnFrame_12
d_mkReturnFrame''_140 = ReturnFrame
-- ZAM.InterpreterExtractable.getEnvValue
d_getEnvValue_142 ::
  Integer ->
  MAlonzo.Code.Agda.Builtin.List.T_List_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18 ->
  MAlonzo.Code.Agda.Builtin.Maybe.T_Maybe_10
    () MAlonzo.Code.Z90ZAM.Values.T_Value_18
d_getEnvValue_142 = hsGetEnvValue
-- ZAM.InterpreterExtractable._==Byte_
d__'61''61'Byte__144 :: T_Word8_26 -> T_Word8_26 -> Bool
d__'61''61'Byte__144 = (==)
-- ZAM.InterpreterExtractable.codeAddrZero
d_codeAddrZero_146 :: T_CodeAddr_28
d_codeAddrZero_146 = 0
-- ZAM.InterpreterExtractable.execConstByte
d_execConstByte_148 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execConstByte_148 = hsExecConstByte
-- ZAM.InterpreterExtractable.execConstShort
d_execConstShort_164 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execConstShort_164 = hsExecConstShort
-- ZAM.InterpreterExtractable.execAccess
d_execAccess_180 ::
  Integer ->
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execAccess_180 = hsExecAccess
-- ZAM.InterpreterExtractable.execAcc0
d_execAcc0_200 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    AgdaAny AgdaAny T_Error_30 T_State_8
d_execAcc0_200 = coe d_execAccess_180 (coe (0 :: Integer))
-- ZAM.InterpreterExtractable.execAcc1
d_execAcc1_202 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    AgdaAny AgdaAny T_Error_30 T_State_8
d_execAcc1_202 = coe d_execAccess_180 (coe (1 :: Integer))
-- ZAM.InterpreterExtractable.execAcc2
d_execAcc2_204 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    AgdaAny AgdaAny T_Error_30 T_State_8
d_execAcc2_204 = coe d_execAccess_180 (coe (2 :: Integer))
-- ZAM.InterpreterExtractable.execAcc3
d_execAcc3_206 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    AgdaAny AgdaAny T_Error_30 T_State_8
d_execAcc3_206 = coe d_execAccess_180 (coe (3 :: Integer))
-- ZAM.InterpreterExtractable.execAcc4
d_execAcc4_208 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    AgdaAny AgdaAny T_Error_30 T_State_8
d_execAcc4_208 = coe d_execAccess_180 (coe (4 :: Integer))
-- ZAM.InterpreterExtractable.execAcc5
d_execAcc5_210 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    AgdaAny AgdaAny T_Error_30 T_State_8
d_execAcc5_210 = coe d_execAccess_180 (coe (5 :: Integer))
-- ZAM.InterpreterExtractable.execPush
d_execPush_212 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execPush_212 = \s -> Right (s { zamAsp = zamAccu s : zamAsp s })
-- ZAM.InterpreterExtractable.execPushMark
d_execPushMark_220 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execPushMark_220
  = \s -> Right (s { zamAsp = Value 0 : zamAsp s })
-- ZAM.InterpreterExtractable.execLet
d_execLet_224 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execLet_224
  = \s -> Right (s { zamEnv = zamAccu s : zamEnv s, zamCacheSize = zamCacheSize s + 1 })
-- ZAM.InterpreterExtractable.execEndLet
d_execEndLet_234 ::
  Integer ->
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execEndLet_234 = hsExecEndLet
-- ZAM.InterpreterExtractable.execApply
d_execApply_244 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execApply_244 = hsExecApply
-- ZAM.InterpreterExtractable.execAppTerm
d_execAppTerm_272 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execAppTerm_272 = hsExecAppTerm
-- ZAM.InterpreterExtractable.caseFrame
d_caseFrame_296 ::
  T_Frame_10 ->
  (T_ReturnFrame_12 ->
   MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
     () () T_Error_30 T_State_8) ->
  (T_TrapFrame_14 ->
   MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
     () () T_Error_30 T_State_8) ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_caseFrame_296
  = \fr onRet onTrap -> case fr of { FReturn rf -> onRet rf; FTrap tf -> onTrap tf }
-- ZAM.InterpreterExtractable.handleReturnFrame
d_handleReturnFrame_298 ::
  T_Frame_10 ->
  T_RetStack_22 ->
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_handleReturnFrame_298
  = \fr rsp' s -> case fr of { FReturn rf -> Right (s { zamPc = rfPc rf, zamEnv = rfEnv rf, zamCacheSize = rfCacheSize rf, zamRsp = rsp' }); FTrap _ -> Left (StackErr StackUnderflow) }
-- ZAM.InterpreterExtractable.execReturn
d_execReturn_318 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execReturn_318 = hsExecReturn
-- ZAM.InterpreterExtractable.execGrab
d_execGrab_334 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execGrab_334 = hsExecGrab
-- ZAM.InterpreterExtractable.execStop
d_execStop_380 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execStop_380 = hsExecStop
-- ZAM.InterpreterExtractable.execAddInt
d_execAddInt_384 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execAddInt_384 = hsExecAddInt
-- ZAM.InterpreterExtractable.execSubInt
d_execSubInt_406 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execSubInt_406 = hsExecSubInt
-- ZAM.InterpreterExtractable.execMulInt
d_execMulInt_428 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execMulInt_428 = hsExecMulInt
-- ZAM.InterpreterExtractable.execEq
d_execEq_450 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execEq_450 = hsExecEq
-- ZAM.InterpreterExtractable.execLtInt
d_execLtInt_470 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execLtInt_470 = hsExecLtInt
-- ZAM.InterpreterExtractable.execGtInt
d_execGtInt_492 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execGtInt_492 = hsExecGtInt
-- ZAM.InterpreterExtractable.word8-0
d_word8'45'0_514 :: T_Word8_26
d_word8'45'0_514 = 0
-- ZAM.InterpreterExtractable.word8-1
d_word8'45'1_516 :: T_Word8_26
d_word8'45'1_516 = 1
-- ZAM.InterpreterExtractable.word8-31
d_word8'45'31_518 :: T_Word8_26
d_word8'45'31_518 = 31
-- ZAM.InterpreterExtractable.word8-32
d_word8'45'32_520 :: T_Word8_26
d_word8'45'32_520 = 32
-- ZAM.InterpreterExtractable.word8-33
d_word8'45'33_522 :: T_Word8_26
d_word8'45'33_522 = 33
-- ZAM.InterpreterExtractable.word8-34
d_word8'45'34_524 :: T_Word8_26
d_word8'45'34_524 = 34
-- ZAM.InterpreterExtractable.word8-35
d_word8'45'35_526 :: T_Word8_26
d_word8'45'35_526 = 35
-- ZAM.InterpreterExtractable.word8-36
d_word8'45'36_528 :: T_Word8_26
d_word8'45'36_528 = 36
-- ZAM.InterpreterExtractable.word8-58
d_word8'45'58_530 :: T_Word8_26
d_word8'45'58_530 = 58
-- ZAM.InterpreterExtractable.word8-60
d_word8'45'60_532 :: T_Word8_26
d_word8'45'60_532 = 60
-- ZAM.InterpreterExtractable.word8-61
d_word8'45'61_534 :: T_Word8_26
d_word8'45'61_534 = 61
-- ZAM.InterpreterExtractable.word8-62
d_word8'45'62_536 :: T_Word8_26
d_word8'45'62_536 = 62
-- ZAM.InterpreterExtractable.word8-63
d_word8'45'63_538 :: T_Word8_26
d_word8'45'63_538 = 63
-- ZAM.InterpreterExtractable.word8-64
d_word8'45'64_540 :: T_Word8_26
d_word8'45'64_540 = 64
-- ZAM.InterpreterExtractable.word8-68
d_word8'45'68_542 :: T_Word8_26
d_word8'45'68_542 = 68
-- ZAM.InterpreterExtractable.word8-69
d_word8'45'69_544 :: T_Word8_26
d_word8'45'69_544 = 69
-- ZAM.InterpreterExtractable.word8-73
d_word8'45'73_546 :: T_Word8_26
d_word8'45'73_546 = 73
-- ZAM.InterpreterExtractable.word8-75
d_word8'45'75_548 :: T_Word8_26
d_word8'45'75_548 = 75
-- ZAM.InterpreterExtractable.word8-82
d_word8'45'82_550 :: T_Word8_26
d_word8'45'82_550 = 82
-- ZAM.InterpreterExtractable.word8-83
d_word8'45'83_552 :: T_Word8_26
d_word8'45'83_552 = 83
-- ZAM.InterpreterExtractable.word8-84
d_word8'45'84_554 :: T_Word8_26
d_word8'45'84_554 = 84
-- ZAM.InterpreterExtractable.word8-93
d_word8'45'93_556 :: T_Word8_26
d_word8'45'93_556 = 93
-- ZAM.InterpreterExtractable.word8-95
d_word8'45'95_558 :: T_Word8_26
d_word8'45'95_558 = 95
-- ZAM.InterpreterExtractable.word8-96
d_word8'45'96_560 :: T_Word8_26
d_word8'45'96_560 = 96
-- ZAM.InterpreterExtractable.execute
d_execute_562 ::
  T_Word8_26 ->
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_execute_562 = hsExecute
-- ZAM.InterpreterExtractable.step
d_step_568 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_step_568 = hsStep
-- ZAM.InterpreterExtractable.runWithFuel
d_runWithFuel_584 ::
  Integer ->
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_runWithFuel_584 = hsRunWithFuel
-- ZAM.InterpreterExtractable.run
d_run_608 ::
  T_State_8 ->
  MAlonzo.Code.Foreign.Haskell.Either.T_Either_22
    () () T_Error_30 T_State_8
d_run_608 = hsRunWithFuel 1000000
-- ZAM.InterpreterExtractable.getResult
d_getResult_612 ::
  T_State_8 -> MAlonzo.Code.Z90ZAM.Values.T_Value_18
d_getResult_612 = zamAccu
