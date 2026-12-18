module Main where

import System.Environment (getArgs)
import System.Exit (exitWith, ExitCode(..))
import qualified Data.ByteString as BS

import ZAM
import Emit
import Parser (parse)

import qualified RuntimeModel as RM

-- | Parsed command-line arguments
newtype ParsedArgs = ParsedArgs {
    paRemaining :: [String]
}

-- | Parse command-line arguments
parseArgs :: [String] -> ParsedArgs
parseArgs = go (ParsedArgs [])
  where
    go acc [] = acc { paRemaining = reverse (paRemaining acc) }
    go acc ("-h" : rest) = go (acc { paRemaining = "-h" : paRemaining acc }) rest
    go acc ("--help" : rest) = go (acc { paRemaining = "--help" : paRemaining acc }) rest
    go acc (x : rest) = go (acc { paRemaining = x : paRemaining acc }) rest

-- | Compile a Lambda expression to bytecode file
compileToFile :: FilePath -> Lambda -> IO ()
compileToFile path expr = do
    let phr = testCompile expr
    let (code, dataBytes) = emitZAM phr
    writeExecutable path code dataBytes

-- | Run a bytecode file with the Haskell runtime
runBytecode :: FilePath -> IO ()
runBytecode path = do
    putStrLn $ "Running " ++ path ++ " with Haskell runtime..."
    code <- BS.readFile path
    let cfg = RM.defaultConfig { RM.cfgTraceEnabled = False }
    case RM.runBytecodeFile cfg code (RM.runUntilStop >> RM.getResult) of
        Left err -> do
            putStrLn $ "Error: " ++ show err
            exitWith (ExitFailure 1)
        Right (val, _state) -> do
            putStrLn $ "Result: " ++ show val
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

printUsage :: IO ()
printUsage = do
    putStrLn "Usage: zam [OPTIONS] [source_file.ml]"
    putStrLn ""
    putStrLn "Options:"
    putStrLn "  -h, --help                  Show this help message"
    putStrLn ""
    putStrLn "Examples:"
    putStrLn "  zam                              # Run built-in examples"
    putStrLn "  zam data/factorial.ml            # Compile and run"

main :: IO ()
main = do
    args <- getArgs
    let parsed = parseArgs args

    -- Check for help
    if paRemaining parsed == ["-h"] || paRemaining parsed == ["--help"]
        then printUsage
        else case paRemaining parsed of
            [] -> runExamples
            [srcFile] -> compileAndRun srcFile
            _ -> do
                putStrLn "Error: Too many arguments."
                printUsage
                exitWith (ExitFailure 1)
