{-# LANGUAGE OverloadedStrings #-}

module Main where

import System.Environment (getArgs)
import System.Exit (exitFailure, exitSuccess)
import System.Process (readProcess, callProcess)
import System.IO
import qualified Data.ByteString as BS
import Data.List (isPrefixOf, isInfixOf)
import Data.Algorithm.Diff

-- Trace event representation
data TraceEvent = TraceEvent {
    teLine :: String
} deriving (Show, Eq)

-- Parse trace file
parseTrace :: FilePath -> IO [TraceEvent]
parseTrace filepath = do
    content <- readFile filepath
    let lines' = filter (not . null) $ lines content
    return $ map TraceEvent $ filter (not . isComment) lines'
  where
    isComment line = null line || "#" `isPrefixOf` line || "DEBUG" `isPrefixOf` line

-- Normalize trace for comparison (abstract addresses, etc.)
normalize :: TraceEvent -> TraceEvent
normalize (TraceEvent line) = TraceEvent $ unwords $ map normWord $ words line
  where
    normWord w
        | "0x" `isPrefixOf` w = "<ADDR>"
        | "B#0x" `isPrefixOf` w = "B#<PTR>"
        | "B#" `isPrefixOf` w = "B#<PTR>"
        | "pc=" `isInfixOf` w = "pc=<ADDR>"
        | otherwise = w

-- Compare two trace files
compareTraces :: [TraceEvent] -> [TraceEvent] -> IO Bool
compareTraces haskellEvents cEvents = do
    putStrLn "\n========================================="
    putStrLn "Trace Comparison Results"
    putStrLn "========================================="
    
    let normH = map normalize haskellEvents
    let normC = map normalize cEvents
    
    let diff = getDiff normH normC
    
    let matches = [e | Both e _ _ <- diff]
    let onlyH = [e | First e <- diff]
    let onlyC = [e | Second e <- diff]
    
    putStrLn $ "Haskell events: " ++ show (length haskellEvents)
    putStrLn $ "C events:       " ++ show (length cEvents)
    putStrLn $ "Matches:        " ++ show (length matches)
    putStrLn $ "Only Haskell:   " ++ show (length onlyH)
    putStrLn $ "Only C:         " ++ show (length onlyC)
    
    -- Show first 30 differences
    putStrLn "\nFirst 30 events:"
    putStrLn (replicate 50 '-')
    mapM_ showDiff (take 30 diff)
    
    return (null onlyH && null onlyC)

showDiff :: Diff TraceEvent -> IO ()
showDiff (Both e _ _) = putStrLn $ "  ✓ " ++ teLine e
showDiff (First e)    = putStrLn $ "  < " ++ teLine e ++ "  [Haskell only]"
showDiff (Second e)   = putStrLn $ "  > " ++ teLine e ++ "  [C only]"

data Diff a = First a | Second a | Both a a Bool

getDiff :: Eq a => [a] -> [a] -> [Diff a]
getDiff [] [] = []
getDiff [] (y:ys) = Second y : getDiff [] ys
getDiff (x:xs) [] = First x : getDiff xs []
getDiff (x:xs) (y:ys)
    | x == y    = Both x y True : getDiff xs ys
    | otherwise = First x : Second y : getDiff xs ys

-- Generate Haskell trace
generateHaskellTrace :: FilePath -> FilePath -> IO ()
generateHaskellTrace bytecodePath tracePath = do
    putStrLn "Generating Haskell trace..."
    code <- BS.readFile bytecodePath
    
    -- We'll use GHCi to run the model
    let script = unlines
            [ ":set -XOverloadedStrings"
            , "import RuntimeModel"
            , "import qualified Data.ByteString as BS"
            , "code <- BS.readFile " ++ show bytecodePath
            , "let cfg = defaultConfig { cfgTraceEnabled = True, cfgMaxSteps = 10000 }"
            , "case runBytecode cfg code of"
            , "    Left err -> putStrLn (\"ERROR: \" ++ show err)"
            , "    Right (val, traces) -> do"
            , "        writeFile " ++ show tracePath ++ " (unlines (map show (reverse traces)))"
            , "        putStrLn (\"Result: \" ++ show val)"
            ]
    
    result <- readProcess "ghc" ["-e", script] ""
    putStrLn result

-- Generate C trace  
generateCTrace :: FilePath -> FilePath -> IO ()
generateCTrace bytecodePath tracePath = do
    putStrLn "Generating C trace..."
    let env = [("ZAM_TRACE", tracePath)]
    -- Run with 2-second timeout in case of infinite loop
    callProcess "timeout" ["2", "./runtime/camlrun", bytecodePath]
    return ()

main :: IO ()
main = do
    args <- getArgs
    case args of
        [bytecode] -> do
            putStrLn "========================================="
            putStrLn "Differential Testing: Haskell vs C"
            putStrLn "========================================="
            putStrLn $ "Bytecode: " ++ bytecode
            
            let haskellTrace = "/tmp/haskell.trace"
            let cTrace = "/tmp/c.trace"
            
            -- Generate traces
            generateHaskellTrace bytecode haskellTrace
            generateCTrace bytecode cTrace
            
            -- Parse and compare
            hEvents <- parseTrace haskellTrace
            cEvents <- parseTrace cTrace
            
            match <- compareTraces hEvents cEvents
            
            putStrLn "\n========================================="
            if match
            then do
                putStrLn "✓ SUCCESS: Traces match!"
                exitSuccess
            else do
                putStrLn "✗ FAILURE: Traces diverge!"
                exitFailure
                
        _ -> do
            putStrLn "Usage: differential-test <bytecode-file>"
            putStrLn "Example: cabal exec differential-test -- data/factorial.ml.byt"
            exitFailure
