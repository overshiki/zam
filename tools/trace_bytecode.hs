-- | Bytecode trace tool — run with:
--   cabal exec -- runhaskell -izam-runtime-model/src tools/trace_bytecode.hs <file.byt>
--
-- Requires zam-runtime-model to be built first: cabal build zam-runtime-model
{- cabal:
build-depends: base, bytestring, zam-runtime-model
-}
{-# LANGUAGE OverloadedStrings #-}
import RuntimeModel
import qualified Data.ByteString as BS
import System.Environment (getArgs)
import System.Exit (exitFailure)

main :: IO ()
main = do
    args <- getArgs
    case args of
        [filepath] -> do
            code <- BS.readFile filepath
            putStrLn $ "Tracing: " ++ filepath
            putStrLn $ "Code size: " ++ show (BS.length code) ++ " bytes"
            traceExecution defaultConfig { cfgTraceEnabled = True } code
        _ -> do
            putStrLn "Usage: cabal exec -- runhaskell -izam-runtime-model/src tools/trace_bytecode.hs <bytecode.byt>"
            exitFailure
