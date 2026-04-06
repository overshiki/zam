module Main where

import System.Environment (getArgs)
import System.Process (callProcess)
import System.Exit (exitWith, ExitCode(..))
import qualified Data.ByteString as BS

import ZAM
import Emit
import Parser (parse)

-- | Compile a Lambda expression to bytecode file
compileToFile :: FilePath -> Lambda -> IO ()
compileToFile path expr = do
    let phr = testCompile expr
    let (code, dataBytes) = emitZAM phr
    writeExecutable path code dataBytes

-- | Run a bytecode file with the runtime
runBytecode :: FilePath -> IO ()
runBytecode path = do
    putStrLn $ "Running " ++ path ++ "..."
    callProcess "runtime/camlrun" [path]
    putStrLn $ path ++ " finished.\n"

-- | Compile and run a source file
compileAndRun :: FilePath -> IO ()
compileAndRun srcPath = do
    putStrLn $ "Compiling " ++ srcPath ++ "..."
    src <- readFile srcPath
    case parse src of
        Left err -> do
            putStrLn $ "Parse error: " ++ err
            exitWith (ExitFailure 1)
        Right expr -> do
            let outPath = srcPath ++ ".byt"
            compileToFile outPath expr
            runBytecode outPath

-- | Run built-in examples
runExamples :: IO ()
runExamples = do
    -- Example 1: let x = 1 in x + 2
    putStrLn "Running example1 (let x = 1 in x + 2)..."
    compileToFile "test-suite/fixtures/example1.byt" example1
    runBytecode "test-suite/fixtures/example1.byt"
    
    -- Example 2: if true then 1 else 2
    putStrLn "Running example2 (if true then 1 else 2)..."
    compileToFile "test-suite/fixtures/example2.byt" example2
    runBytecode "test-suite/fixtures/example2.byt"
    
    -- Factorial
    putStrLn "Running factorial..."
    compileToFile "test-suite/fixtures/factorial.byt" factorial
    runBytecode "test-suite/fixtures/factorial.byt"

main :: IO ()
main = do
    args <- getArgs
    case args of
        [] -> runExamples
        [srcFile] -> compileAndRun srcFile
        _ -> do
            putStrLn "Usage: zam [source_file.ml]"
            putStrLn "  If no file is given, runs built-in examples."
            exitWith (ExitFailure 1)
