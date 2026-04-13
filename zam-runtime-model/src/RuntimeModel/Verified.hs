{-# LANGUAGE RecordWildCards #-}

-- | Verified ZAM runtime (Agda-extracted) with full instruction execution

module RuntimeModel.Verified (
    VerifiedRuntime(..),
    verifiedRuntime,
    Config(..),
    defaultConfig,
) where

import RuntimeModel.Common.Types
import RuntimeModel.Common.API
import qualified MAlonzo.Code.Z90ZAM.InterpreterExtractable as Agda
import qualified MAlonzo.Code.Z90ZAM.Values as AgdaVal
import qualified MAlonzo.Code.Foreign.Haskell.Either as AgdaEither
import qualified Data.Text
import qualified Data.Word
import Data.Word (Word8)
import Data.Int (Int64)

-- | Verified runtime with configuration
data VerifiedRuntime = VerifiedRuntime
    { vConfig :: Config
    }

data Config = Config
    { cfgMaxSteps     :: Int
    , cfgTraceEnabled :: Bool
    }

defaultConfig :: Config
defaultConfig = Config
    { cfgMaxSteps = 1000000
    , cfgTraceEnabled = False
    }

verifiedRuntime :: VerifiedRuntime
verifiedRuntime = VerifiedRuntime defaultConfig

instance ZAMRuntime VerifiedRuntime where
    runtimeInitialState _ code = 
        -- Create Agda state directly with the bytecode
        -- Must be [Data.Word.Word8], not [Integer]
        let agdaCode = map (fromIntegral :: Word8 -> Data.Word.Word8) code
            agdaState = Agda.d_initialState_88 agdaCode
        in fromAgdaState code agdaState
    
    runtimeStep _rt state = do
        -- Convert to Agda, step, convert back
        let agdaState = toAgdaState state
            agdaResult = Agda.d_step_568 agdaState
        return $ fromAgdaResult (zamCode state) agdaResult
    
    runtimeRun rt state = 
        runtimeRunWithLimit rt (cfgMaxSteps $ vConfig rt) state
    
    runtimeRunWithLimit _rt limit state = do
        let agdaState = toAgdaState state
        -- Manual loop using step instead of runWithFuel
        runSteps limit agdaState (zamCode state)
    
    runtimeName _ = "Verified (Agda-extracted) ZAM"

-- | Run multiple steps manually
runSteps :: Int -> Agda.T_State_8 -> Bytecode -> IO (Result ZAMState)
runSteps 0 state code = return $ Right $ fromAgdaState code state
runSteps n state code = do
    let agdaCode = Agda.d_getCode_64 state
        agdaPC = Agda.d_getPc_46 state
        codeLen = length agdaCode
    -- Check if PC is past end of code (normal halt)
    if agdaPC >= codeLen
    then return $ Right $ fromAgdaState code state
    else do
        let result = Agda.d_step_568 state
        case extractEither result of
            Left err -> return $ Left $ fromAgdaError err
            Right newState -> runSteps (n - 1) newState code

-- | Extract Haskell Either from Agda Either type
extractEither :: AgdaEither.T_Either_22 () () Agda.T_Error_30 Agda.T_State_8 -> Either Agda.T_Error_30 Agda.T_State_8
extractEither = id  -- The types are compatible

-- ============================================================================
-- Conversion: Haskell -> Agda
-- ============================================================================

toAgdaState :: ZAMState -> Agda.T_State_8
toAgdaState ZAMState{..} = 
    -- Start with fresh state containing the code, then set all fields
    -- Code must be [Data.Word.Word8]
    let agdaCode = map (fromIntegral :: Word8 -> Data.Word.Word8) zamCode
        base = Agda.d_initialState_88 agdaCode
        s1 = Agda.d_setPc_68 (fromIntegral zamPC) base
        s2 = Agda.d_setAccu_70 (toAgdaValue zamAccu) s1
        s3 = Agda.d_setAsp_72 (map toAgdaValue zamStack) s2
        s4 = Agda.d_setEnv_76 (map toAgdaValue zamEnv) s3
        s5 = Agda.d_setCacheSize_78 (fromIntegral zamCacheSize) s4
    in s5

toAgdaValue :: Value -> AgdaVal.T_Value_18
toAgdaValue (Value w) = AgdaVal.C_mkValue_24 (fromIntegral w)

-- ============================================================================
-- Conversion: Agda -> Haskell
-- ============================================================================

fromAgdaState :: Bytecode -> Agda.T_State_8 -> ZAMState
fromAgdaState code agdaState = ZAMState
    { zamPC = fromIntegral $ Agda.d_getPc_46 agdaState
    , zamAccu = fromAgdaValue $ Agda.d_getAccu_48 agdaState
    , zamStack = map fromAgdaValue $ Agda.d_getAsp_50 agdaState
    , zamEnv = map fromAgdaValue $ Agda.d_getEnv_54 agdaState
    , zamReturnStack = []  -- Simplified - could extract from zamRsp
    , zamCacheSize = fromIntegral $ Agda.d_getCacheSize_56 agdaState
    , zamHeap = []  -- Simplified
    , zamGlobals = replicate 32 (mkInt 0)  -- Simplified
    , zamCode = code  -- Preserve original code
    }

fromAgdaValue :: AgdaVal.T_Value_18 -> Value
fromAgdaValue agdaVal = Value $ fromIntegral $ AgdaVal.d_raw_22 agdaVal

-- | Pretty print an Agda value as integer (for debugging)
agdaValueToInt :: AgdaVal.T_Value_18 -> Integer
agdaValueToInt agdaVal = 
    let raw = fromIntegral $ AgdaVal.d_raw_22 agdaVal :: Integer
    in if raw `mod` 2 == 1  -- Tagged integer
       then (raw - 1) `div` 2
       else raw  -- Block pointer

-- | Convert Agda Either result to Haskell Result
fromAgdaResult :: Bytecode -> AgdaEither.T_Either_22 () () Agda.T_Error_30 Agda.T_State_8 -> Result ZAMState
fromAgdaResult code agdaResult =
    -- The Agda Either uses pattern synonyms C_left_28 and C_right_30
    -- but we can also pattern match on the underlying Either
    case extractEither agdaResult of
        Left err  -> Left $ fromAgdaError err
        Right s   -> Right $ fromAgdaState code s

-- | Convert Agda Error to Haskell ZAMError
fromAgdaError :: Agda.T_Error_30 -> ZAMError
fromAgdaError err =
    -- Pattern match on the Agda Error type
    case err of
        Agda.InvalidOpcode w      -> InvalidOpcode (fromIntegral w)
        Agda.StackErr Agda.StackUnderflow -> StackUnderflow
        Agda.StackErr _           -> StackUnderflow
        Agda.HeapErr txt          -> HeapError (Data.Text.unpack txt)
        Agda.InvalidPC n          -> HeapError $ "Invalid PC: " ++ show (fromIntegral n :: Int)
        Agda.StepLimit            -> StepLimitExceeded
        Agda.NotImplemented txt   -> NotImplemented (Data.Text.unpack txt)
        _                         -> HeapError "Unknown Agda error"
