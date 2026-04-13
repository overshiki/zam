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

module MAlonzo.Code.Z90ZAM.Values where

import MAlonzo.RTE (coe, erased, AgdaAny, addInt, subInt, mulInt,
                    quotInt, remInt, geqInt, ltInt, eqInt, add64, sub64, mul64, quot64,
                    rem64, lt64, eq64, word64FromNat, word64ToNat)
import qualified MAlonzo.RTE
import qualified Data.Text
import qualified MAlonzo.Code.Agda.Builtin.Bool
import qualified MAlonzo.Code.Agda.Builtin.Int
import qualified MAlonzo.Code.Agda.Builtin.List
import qualified MAlonzo.Code.Agda.Builtin.Nat
import qualified MAlonzo.Code.Agda.Builtin.Word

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
-- ZAM.Values._&_
d__'38'__4 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d__'38'__4 = (Data.Bits..&.)
-- ZAM.Values._∣_
d__'8739'__6 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d__'8739'__6 = (Data.Bits..|.)
-- ZAM.Values._<<_
d__'60''60'__8 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d__'60''60'__8 = \ x y -> Data.Bits.shiftL x (fromIntegral y)
-- ZAM.Values._>>_
d__'62''62'__10 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d__'62''62'__10 = \ x y -> Data.Bits.shiftR x (fromIntegral y)
-- ZAM.Values.word64-0
d_word64'45'0_12 :: MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_word64'45'0_12 = 0
-- ZAM.Values.word64-1
d_word64'45'1_14 :: MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_word64'45'1_14 = 1
-- ZAM.Values.word64-2
d_word64'45'2_16 :: MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_word64'45'2_16 = 2
-- ZAM.Values.Value
d_Value_18 = ()
type T_Value_18 = Value
pattern C_mkValue_24 a0 = Value a0
check_mkValue_24 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 -> T_Value_18
check_mkValue_24 = Value
cover_Value_18 :: Value -> ()
cover_Value_18 x
  = case x of
      Value _ -> ()
-- ZAM.Values.Value.raw
d_raw_22 :: T_Value_18 -> MAlonzo.RTE.Word64
d_raw_22 v0
  = case coe v0 of
      C_mkValue_24 v1 -> coe v1
      _ -> MAlonzo.RTE.mazUnreachableError
-- ZAM.Values.isInt
d_isInt_26 :: T_Value_18 -> Bool
d_isInt_26 = \ v -> ((raw v) Data.Bits..&. 1) == 1
-- ZAM.Values.isBlock
d_isBlock_30 :: T_Value_18 -> Bool
d_isBlock_30 = \ v -> not (((raw v) Data.Bits..&. 1) == 1)
-- ZAM.Values.intToWord64
d_intToWord64_34 ::
  Integer -> MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_intToWord64_34 = fromIntegral
-- ZAM.Values.word64ToInt
d_word64ToInt_36 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 -> Integer
d_word64ToInt_36 = fromIntegral
-- ZAM.Values.word64FromNat
d_word64FromNat_38 ::
  Integer -> MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_word64FromNat_38 = fromIntegral
-- ZAM.Values.valLong
d_valLong_40 :: Integer -> T_Value_18
d_valLong_40
  = \ n -> Value (fromIntegral ((n `Data.Bits.shiftL` 1) Data.Bits..|. 1))
-- ZAM.Values.longVal
d_longVal_44 :: T_Value_18 -> Integer
d_longVal_44 = \ v -> fromIntegral ((raw v) `Data.Bits.shiftR` 1)
-- ZAM.Values.valLong-longVal-roundtrip
d_valLong'45'longVal'45'roundtrip_50
  = error
      "MAlonzo Runtime Error: postulate evaluated: ZAM.Values.valLong-longVal-roundtrip"
-- ZAM.Values.markValue
d_markValue_52 :: T_Value_18
d_markValue_52 = Value 0
-- ZAM.Values.Color
d_Color_54 = ()
type T_Color_54 = Color
pattern C_White_56 = White
pattern C_Gray_58 = Gray
pattern C_Blue_60 = Blue
pattern C_Black_62 = Black
check_White_56 :: T_Color_54
check_White_56 = White
check_Gray_58 :: T_Color_54
check_Gray_58 = Gray
check_Blue_60 :: T_Color_54
check_Blue_60 = Blue
check_Black_62 :: T_Color_54
check_Black_62 = Black
cover_Color_54 :: Color -> ()
cover_Color_54 x
  = case x of
      White -> ()
      Gray -> ()
      Blue -> ()
      Black -> ()
-- ZAM.Values.colorVal
d_colorVal_64 :: T_Color_54 -> Integer
d_colorVal_64
  = \ c -> case c of { White -> 0; Gray -> 1; Blue -> 2; Black -> 3 }
-- ZAM.Values.Tag
d_Tag_66 :: ()
d_Tag_66 = erased
-- ZAM.Values.closureTag
d_closureTag_68 :: Integer
d_closureTag_68 = 251
-- ZAM.Values.floatTag
d_floatTag_70 :: Integer
d_floatTag_70 = 253
-- ZAM.Values.arrayTag
d_arrayTag_72 :: Integer
d_arrayTag_72 = 254
-- ZAM.Values.Header
d_Header_74 = ()
type T_Header_74 = Header
pattern C_mkHeader''_88 a0 a1 a2 = Header a0 a1 a2
check_mkHeader''_88 ::
  Integer -> T_Color_54 -> Integer -> T_Header_74
check_mkHeader''_88 = Header
cover_Header_74 :: Header -> ()
cover_Header_74 x
  = case x of
      Header _ _ _ -> ()
-- ZAM.Values.Header.hWosize
d_hWosize_82 :: T_Header_74 -> Integer
d_hWosize_82 v0
  = case coe v0 of
      C_mkHeader''_88 v1 v2 v3 -> coe v1
      _ -> MAlonzo.RTE.mazUnreachableError
-- ZAM.Values.Header.hColor
d_hColor_84 :: T_Header_74 -> T_Color_54
d_hColor_84 v0
  = case coe v0 of
      C_mkHeader''_88 v1 v2 v3 -> coe v2
      _ -> MAlonzo.RTE.mazUnreachableError
-- ZAM.Values.Header.hTag
d_hTag_86 :: T_Header_74 -> Integer
d_hTag_86 v0
  = case coe v0 of
      C_mkHeader''_88 v1 v2 v3 -> coe v3
      _ -> MAlonzo.RTE.mazUnreachableError
-- ZAM.Values.shiftL10
d_shiftL10_90 ::
  Integer -> MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_shiftL10_90 = \ n -> fromIntegral n `Data.Bits.shiftL` 10
-- ZAM.Values.shiftL8
d_shiftL8_92 ::
  Integer -> MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_shiftL8_92 = \ n -> fromIntegral n `Data.Bits.shiftL` 8
-- ZAM.Values.word64-or3
d_word64'45'or3_94 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 ->
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_word64'45'or3_94 = \ a b c -> a Data.Bits..|. b Data.Bits..|. c
-- ZAM.Values.mkHeader
d_mkHeader_96 ::
  T_Header_74 -> MAlonzo.Code.Agda.Builtin.Word.T_Word64_6
d_mkHeader_96
  = \ h -> (fromIntegral (hWosize h) `Data.Bits.shiftL` 10) Data.Bits..|. (fromIntegral ((case (hColor h) of { White -> 0; Gray -> 1; Blue -> 2; Black -> 3 })) `Data.Bits.shiftL` 8) Data.Bits..|. fromIntegral (hTag h)
-- ZAM.Values.shiftR10
d_shiftR10_100 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 -> Integer
d_shiftR10_100 = \ w -> fromIntegral (w `Data.Bits.shiftR` 10)
-- ZAM.Values.and3-mask
d_and3'45'mask_102 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 -> Integer
d_and3'45'mask_102 = \ w -> fromIntegral (w Data.Bits..&. 3)
-- ZAM.Values.and-ff-mask
d_and'45'ff'45'mask_104 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 -> Integer
d_and'45'ff'45'mask_104
  = \ w -> fromIntegral (w Data.Bits..&. 0xFF)
-- ZAM.Values.decodeColor
d_decodeColor_106 :: Integer -> T_Color_54
d_decodeColor_106
  = \ n -> case n of { 0 -> White; 1 -> Gray; 2 -> Blue; _ -> Black }
-- ZAM.Values.decodeHeader
d_decodeHeader_108 ::
  MAlonzo.Code.Agda.Builtin.Word.T_Word64_6 -> T_Header_74
d_decodeHeader_108
  = \ w -> Header (fromIntegral (w `Data.Bits.shiftR` 10)) (case (w `Data.Bits.shiftR` 8) Data.Bits..&. 3 of { 0 -> White; 1 -> Gray; 2 -> Blue; _ -> Black }) (fromIntegral (w Data.Bits..&. 0xFF))
-- ZAM.Values.Block
d_Block_112 = ()
type T_Block_112 = Block
pattern C_mkBlock_122 a0 a1 = Block a0 a1
check_mkBlock_122 ::
  T_Header_74 ->
  MAlonzo.Code.Agda.Builtin.List.T_List_10 () T_Value_18 ->
  T_Block_112
check_mkBlock_122 = Block
cover_Block_112 :: Block -> ()
cover_Block_112 x
  = case x of
      Block _ _ -> ()
-- ZAM.Values.Block.bHeader
d_bHeader_118 :: T_Block_112 -> T_Header_74
d_bHeader_118 v0
  = case coe v0 of
      C_mkBlock_122 v1 v2 -> coe v1
      _ -> MAlonzo.RTE.mazUnreachableError
-- ZAM.Values.Block.bFields
d_bFields_120 :: T_Block_112 -> [T_Value_18]
d_bFields_120 v0
  = case coe v0 of
      C_mkBlock_122 v1 v2 -> coe v2
      _ -> MAlonzo.RTE.mazUnreachableError
-- ZAM.Values.Closure
d_Closure_124 = ()
type T_Closure_124 = Closure
pattern C_mkClosure''_134 a0 a1 = Closure a0 a1
check_mkClosure''_134 ::
  Integer ->
  MAlonzo.Code.Agda.Builtin.List.T_List_10 () T_Value_18 ->
  T_Closure_124
check_mkClosure''_134 = Closure
cover_Closure_124 :: Closure -> ()
cover_Closure_124 x
  = case x of
      Closure _ _ -> ()
-- ZAM.Values.Closure.cCode
d_cCode_130 :: T_Closure_124 -> Integer
d_cCode_130 v0
  = case coe v0 of
      C_mkClosure''_134 v1 v2 -> coe v1
      _ -> MAlonzo.RTE.mazUnreachableError
-- ZAM.Values.Closure.cEnv
d_cEnv_132 :: T_Closure_124 -> [T_Value_18]
d_cEnv_132 v0
  = case coe v0 of
      C_mkClosure''_134 v1 v2 -> coe v2
      _ -> MAlonzo.RTE.mazUnreachableError
-- ZAM.Values.Addr
d_Addr_136 = ()
type T_Addr_136 = Addr
pattern C_mkAddr_142 a0 = Addr a0
check_mkAddr_142 :: Integer -> T_Addr_136
check_mkAddr_142 = Addr
cover_Addr_136 :: Addr -> ()
cover_Addr_136 x
  = case x of
      Addr _ -> ()
-- ZAM.Values.Addr.unAddr
d_unAddr_140 :: T_Addr_136 -> Integer
d_unAddr_140 v0
  = case coe v0 of
      C_mkAddr_142 v1 -> coe v1
      _ -> MAlonzo.RTE.mazUnreachableError
-- ZAM.Values.CodeAddr
d_CodeAddr_144 :: ()
d_CodeAddr_144 = erased
-- ZAM.Values.DecodedValue
d_DecodedValue_146 = ()
data T_DecodedValue_146
  = C_DVInt_148 Integer | C_DVBlock_150 T_Block_112 |
    C_DVClosure_152 T_Closure_124
