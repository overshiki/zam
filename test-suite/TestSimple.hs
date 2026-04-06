#!/usr/bin/env runhaskell
{-# LANGUAGE OverloadedStrings #-}

module Main where

import RuntimeModel
import qualified Data.ByteString as BS

main :: IO ()
main = do
    code <- BS.readFile "/tmp/simple.byt"
    let cfg = defaultConfig { cfgTraceEnabled = True }
    putStrLn "Running simple test..."
    case runBytecode cfg code of
        Left err -> putStrLn $ "Error: " ++ show err
        Right (val, traces) -> do
            putStrLn $ "Result: " ++ show val
            putStrLn $ "Trace events: " ++ show (length traces)
            mapM_ print traces
