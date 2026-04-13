{-# LANGUAGE TypeFamilies #-}

-- | Unified API for ZAM runtimes (both handwritten and verified)

module RuntimeModel.Common.API (
    -- Re-exports from Types for convenience
    module RuntimeModel.Common.Types,
    -- * Runtime type class
    ZAMRuntime(..),
    
    -- * Common operations
    loadBytecode,
    traceExecution,
) where

import RuntimeModel.Common.Types
import Text.Printf (printf)

-- | Type class for ZAM runtime implementations
class ZAMRuntime r where
    -- | Create initial state from bytecode
    runtimeInitialState :: r -> Bytecode -> ZAMState
    
    -- | Execute single instruction, return new state
    runtimeStep :: r -> ZAMState -> IO (Result ZAMState)
    
    -- | Run to completion (or step limit)
    runtimeRun :: r -> ZAMState -> IO (Result ZAMState)
    
    -- | Run with custom step limit
    runtimeRunWithLimit :: r -> Int -> ZAMState -> IO (Result ZAMState)
    
    -- | Get runtime name
    runtimeName :: r -> String

-- | Load bytecode from file
loadBytecode :: FilePath -> IO (Either String Bytecode)
loadBytecode path = do
    content <- readFile path
    -- Simple: treat as binary, one byte per char
    return $ Right $ map (fromIntegral . fromEnum) content

-- | Trace execution step by step
traceExecution :: ZAMRuntime r => r -> ZAMState -> IO ()
traceExecution rt state = do
    putStrLn $ "=== " ++ runtimeName rt ++ " Execution Trace ==="
    go state (0 :: Integer)
  where
    go s n = do
        putStrLn $ printf "Step %d: PC=%d Accu=%s" (n :: Integer) (zamPC s) (ppValue $ zamAccu s)
        result <- runtimeStep rt s
        case result of
            Left err -> putStrLn $ "Error: " ++ ppError err
            Right s' -> go s' (n + 1)
