#!/usr/bin/env runhaskell
{-# LANGUAGE OverloadedStrings #-}

module Main where

import RuntimeModel
import qualified Data.ByteString as BS
import Control.Monad
import Control.Monad.Except
import Control.Monad.State

main :: IO ()
main = do
    code <- BS.readFile "data/factorial.ml.byt"
    let cfg = defaultConfig { cfgMaxSteps = 100000 }
    putStrLn "Running factorial(11)..."
    case runExcept $ runStateT (runUntilStop >> return ()) (initialState cfg code) of
        Left err -> putStrLn $ "Error: " ++ show err
        Right ((), finalState) -> do
            let result = longVal $ zamAccu finalState
            putStrLn $ "Raw result: " ++ show (zamAccu finalState)
            putStrLn $ "Decoded: " ++ show result
            putStrLn $ "Expected: 39916800 (11!)"
            putStrLn $ "Match: " ++ show (result == 39916800)
            putStrLn $ "Steps: " ++ show (zamStepCount finalState)
