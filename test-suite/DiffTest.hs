#!/usr/bin/env runhaskell
{-# LANGUAGE OverloadedStrings #-}

module Main where

import RuntimeModel
import qualified Data.ByteString as BS
import System.Environment
import System.Process
import System.Exit

main :: IO ()
main = do
    args <- getArgs
    let testFile = if null args then "test-suite/fixtures/example1.byt" else head args
    
    putStrLn $ "Differential Test: " ++ testFile
    putStrLn "=========================================="
    
    -- Run Haskell model
    putStrLn "\n1. Running Haskell model..."
    code <- BS.readFile testFile
    let cfg = defaultConfig { cfgTraceEnabled = True }
    case runBytecode cfg code of
        Left err -> do
            putStrLn $ "   Haskell Error: " ++ show err
        Right (val, traces) -> do
            putStrLn $ "   Haskell Result: " ++ show val
            let hTraceFile = "/tmp/haskell.trace"
            writeFile hTraceFile (unlines (map show traces))
            putStrLn $ "   Trace saved to " ++ hTraceFile
            
            -- Run C runtime
            putStrLn "\n2. Running C runtime..."
            let cTraceFile = "/tmp/c.trace"
            let cmd = "ZAM_TRACE=" ++ cTraceFile ++ " ./runtime/camlrun " ++ testFile
            (exitCode, stdout, stderr) <- readCreateProcessWithExitCode (shell cmd) ""
            
            case exitCode of
                ExitSuccess -> do
                    putStrLn $ "   C Result: Success"
                    putStrLn $ "   Trace saved to " ++ cTraceFile
                    
                    -- Compare traces
                    putStrLn "\n3. Comparing traces..."
                    putStrLn "   (Run: cabal exec trace-compare -- /tmp/haskell.trace /tmp/c.trace)"
                    
                ExitFailure n -> do
                    putStrLn $ "   C Runtime crashed with code: " ++ show n
                    putStrLn $ "   Stderr: " ++ stderr
