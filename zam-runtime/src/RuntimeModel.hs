{-|
Module      : RuntimeModel
Description : Haskell model of the Caml Light ZAM runtime
Copyright   : (c) 2024
License     : MIT

This module provides an executable specification of the ZINC Abstract Machine
(ZAM) used in the Caml Light runtime. It can be used for:

  * Understanding the ZAM semantics
  * Testing bytecode correctness
  * Running compiled @.byt@ programs (see "RuntimeModel.Bytecode")
  * Property-based testing with QuickCheck

Example usage:

>>> import qualified Data.ByteString as BS
>>> bytes <- BS.readFile "data/factorial.ml.byt"
>>> let result = runBytecodeFile defaultConfig bytes (runUntilStop >> getResult)
>>> fmap (show . fst) result
Right "I#120"

-}

module RuntimeModel (
    -- * Core modules
    module RuntimeModel.Values,
    module RuntimeModel.Stacks,
    module RuntimeModel.Heap,
    module RuntimeModel.Bytecode,
    module RuntimeModel.Interpreter,
    
    -- * Convenience functions
    runBytecode,
    traceExecution,
    showTrace
) where

import qualified Data.ByteString as BS
import RuntimeModel.Values
import RuntimeModel.Stacks
import RuntimeModel.Heap
import RuntimeModel.Bytecode
import RuntimeModel.Interpreter

-- | Run bytecode to completion and return the result
runBytecode :: Config -> BS.ByteString -> Either ZAMError (Value, [TraceEvent])
runBytecode cfg code = do
    ((), finalState) <- runZAM cfg code (runUntilStop >> return ())
    return (zamAccu finalState, reverse $ zamTrace finalState)

-- | Run bytecode and show detailed trace
traceExecution :: Config -> BS.ByteString -> IO ()
traceExecution cfg code = case runBytecode cfg code of
    Left err -> putStrLn $ "Error: " ++ show err
    Right (val, traces) -> do
        putStrLn "Execution trace:"
        mapM_ print traces
        putStrLn $ "\nFinal result: " ++ show val

-- | Format trace events for display
showTrace :: [TraceEvent] -> String
showTrace = unlines . map show
