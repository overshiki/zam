#!/usr/bin/env runhaskell
{- cabal:
build-depends: base, bytestring, zam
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
            putStrLn "Usage: trace-bytecode <bytecode.byt>"
            exitFailure
