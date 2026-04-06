#!/usr/bin/env runhaskell
{-# LANGUAGE OverloadedStrings #-}

-- | Trace comparison tool for differential testing
-- Compares execution traces from Haskell model and C runtime
-- Note: Value comparisons are approximate due to different value representations

module Main where

import System.Environment (getArgs)
import System.Exit (exitFailure, exitSuccess)
import Data.List (isPrefixOf)
import qualified Data.Algorithm.Diff as Diff

-- | A trace event
data TraceEvent = TraceEvent {
    teType   :: String,      -- ^ Event type (PUSH, APPLY, etc.)
    teArgs   :: [String]     -- ^ Arguments (values may differ between implementations)
} deriving (Show, Eq)

-- | Parse a Haskell trace line
parseHaskellTrace :: String -> Maybe TraceEvent
parseHaskellTrace line
    | null line = Nothing
    | "TEPrim" `isPrefixOf` line = parseTEPrim line
    | "TELet" `isPrefixOf` line = Just $ TraceEvent "LET" []
    | "TEPush" `isPrefixOf` line = Just $ TraceEvent "PUSH" []
    | "TEAccess" `isPrefixOf` line = parseTEAccess line
    | "TEEndLet" `isPrefixOf` line = Just $ TraceEvent "ENDLET" []
    | "TEReturn" `isPrefixOf` line = Just $ TraceEvent "RETURN" []
    | "TEApply" `isPrefixOf` line = Just $ TraceEvent "APPLY" []
    | "TEGrab" `isPrefixOf` line = Just $ TraceEvent "GRAB" []
    | "TEBranch" `isPrefixOf` line = Just $ TraceEvent "BRANCH" []
    | "TEStop" `isPrefixOf` line = Just $ TraceEvent "STOP" []
    | "TEPc" `isPrefixOf` line = Nothing  -- Skip PC events
    | otherwise = Nothing
  where
    parseTEPrim l = case extractString l of
        Just "STOP" -> Just $ TraceEvent "STOP" []
        Just s | "+" `isPrefixOf` s -> Just $ TraceEvent "ADDINT" []
        Just s | "-" `isPrefixOf` s -> Just $ TraceEvent "SUBINT" []
        Just s | "=" `isPrefixOf` s -> Just $ TraceEvent "EQ" []
        Just s | "CONSTBYTE" `isPrefixOf` s -> Just $ TraceEvent "CONSTBYTE" []
        Just s | "CONSTSHORT" `isPrefixOf` s -> Just $ TraceEvent "CONSTSHORT" []
        _ -> Nothing
    
    extractString s = case dropWhile (/= '"') s of
        '"':rest -> Just $ takeWhile (/= '"') rest
        _ -> Nothing
    
    parseTEAccess l = case words l of
        (_:_:idx:_) -> Just $ TraceEvent "ACCESS" [idx]
        _ -> Nothing

-- | Parse a C trace line
parseCTrace :: String -> Maybe TraceEvent
parseCTrace line
    | null line = Nothing
    | "#" `isPrefixOf` line = Nothing  -- Comment/state
    | otherwise = 
        let parts = words line
        in if null parts 
           then Nothing 
           else case parts of
               ("PRIM":name:_) -> Just $ TraceEvent name []  -- PRIM CONSTBYTE -> CONSTBYTE
               (t:args) -> Just $ TraceEvent t args

-- | Compare two trace events (structure only, not values)
-- Handles naming differences between Haskell and C traces
traceEventsEqual :: TraceEvent -> TraceEvent -> Bool
traceEventsEqual e1 e2 = normalizeType (teType e1) == normalizeType (teType e2)
  where
    -- C uses "PRIM" for primitive operations, Haskell uses specific names
    normalizeType "PRIM" = "PRIM"  -- Will be handled by checking context
    normalizeType t = t
    
    -- For now, just compare exact types (we'll refine this)

-- | Format a trace event for display
formatEvent :: TraceEvent -> String
formatEvent te = teType te

-- | Main comparison function
compareTraces :: [TraceEvent] -> [TraceEvent] -> IO ()
compareTraces haskellEvents cEvents = do
    putStrLn "========================================="
    putStrLn "Trace Comparison: Haskell vs C Runtime"
    putStrLn "(Comparing event structure, not values)"
    putStrLn "=========================================\n"
    
    let diff = Diff.getDiffBy traceEventsEqual haskellEvents cEvents
    
    -- Count statistics
    let matches = length [() | Diff.Both _ _ <- diff]
    let onlyHaskell = length [() | Diff.First _ <- diff]
    let onlyC = length [() | Diff.Second _ <- diff]
    
    putStrLn $ "Haskell events: " ++ show (length haskellEvents)
    putStrLn $ "C events:       " ++ show (length cEvents)
    putStrLn $ "Matches:        " ++ show matches
    putStrLn $ "Only Haskell:   " ++ show onlyHaskell
    putStrLn $ "Only C:         " ++ show onlyC
    putStrLn ""
    
    -- Show differences
    if onlyHaskell > 0 || onlyC > 0
    then do
        putStrLn "Differences (first 30):"
        showDifferences diff
    else do
        putStrLn "All events match!"
    
    -- Summary
    putStrLn "\n========================================="
    if onlyHaskell == 0 && onlyC == 0
    then do
        putStrLn "✓ Traces match perfectly!"
        exitSuccess
    else do
        putStrLn $ "✗ Traces diverge: " ++ show (onlyHaskell + onlyC) ++ " differences"
        exitFailure

-- | Show differences in readable format
showDifferences :: [Diff.Diff TraceEvent] -> IO ()
showDifferences [] = return ()
showDifferences (d:rest) = do
    case d of
        Diff.Both e _ -> return ()  -- Don't show matches
        Diff.First e -> putStrLn $ "  < " ++ formatEvent e ++ " (Haskell only)"
        Diff.Second e -> putStrLn $ "  > " ++ formatEvent e ++ " (C only)"
    showDifferences rest

-- | Parse trace file
parseTraceFile :: (String -> Maybe TraceEvent) -> FilePath -> IO [TraceEvent]
parseTraceFile parser filepath = do
    content <- readFile filepath
    let lines' = lines content
    return $ concatMap (maybe [] (:[]) . parser) lines'

-- | Main entry point
main :: IO ()
main = do
    args <- getArgs
    case args of
        [haskellTrace, cTrace] -> do
            haskellEvents <- parseTraceFile parseHaskellTrace haskellTrace
            cEvents <- parseTraceFile parseCTrace cTrace
            compareTraces haskellEvents cEvents
        _ -> do
            putStrLn "Usage: trace-compare <haskell-trace> <c-trace>"
            putStrLn ""
            putStrLn "Example:"
            putStrLn "  trace-compare /tmp/haskell.trace /tmp/c.trace"
            exitFailure
