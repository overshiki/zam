#!/usr/bin/env runhaskell
{-# LANGUAGE OverloadedStrings #-}

module Main where

import RuntimeModel
import qualified Data.ByteString as BS
import System.Environment

main :: IO ()
main = do
    args <- getArgs
    let file = if null args then "/tmp/simple.byt" else head args
    code <- BS.readFile file
    let cfg = defaultConfig { cfgTraceEnabled = True }
    putStrLn $ "Running " ++ file ++ "..."
    case runBytecode cfg code of
        Left err -> putStrLn $ "Error: " ++ show err
        Right (val, traces) -> do
            putStrLn $ "Result: " ++ show val
            putStrLn "Trace:"
            mapM_ print traces
