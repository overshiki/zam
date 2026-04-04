#!/usr/bin/env runhaskell
{-# LANGUAGE OverloadedStrings #-}

module Main where

import RuntimeModel
import qualified Data.ByteString as BS

-- Create a simple branch test:
-- CONSTBYTE 1
-- PUSH
-- CONSTBYTE 0  ; false condition
-- BRANCHIF 3   ; skip next instruction if false (which it is)
-- CONSTBYTE 99 ; should execute (after branch not taken)
-- STOP
main :: IO ()
main = do
    let code = BS.pack [
            0, 1,       -- CONSTBYTE 1
            73,         -- PUSH
            0, 0,       -- CONSTBYTE 0
            7, 3, 0,    -- BRANCHIF 3
            0, 99,      -- CONSTBYTE 99 (should execute)
            58          -- STOP
            ]
    let cfg = defaultConfig { cfgTraceEnabled = True }
    putStrLn "Running branch test..."
    case runBytecode cfg code of
        Left err -> putStrLn $ "Error: " ++ show err
        Right (val, traces) -> do
            putStrLn $ "Result: " ++ show val
            putStrLn "Trace:"
            mapM_ print traces
