module Main where

import System.Environment (getArgs)
import System.Process (callProcess, readProcess)
import System.Exit (exitWith, ExitCode(..))
import qualified Data.ByteString as BS

import ZAM
import Emit
import Parser (parse)

-- | Which runtime to use for executing bytecode
data Runtime = RuntimeC | RuntimeHaskell | RuntimeRust
    deriving (Eq, Show)

-- | Default runtime (C, for compatibility)
defaultRuntime :: Runtime
defaultRuntime = RuntimeC

-- | Path to each runtime executable
runtimePath :: Runtime -> FilePath
runtimePath RuntimeC       = "zam-runtime-c/camlrun"
runtimePath RuntimeHaskell = "cabal"
runtimePath RuntimeRust    = "target/release/zamrun"

-- | Build the command arguments for running bytecode with a given runtime
runtimeArgs :: Runtime -> FilePath -> [String]
runtimeArgs RuntimeC       path = [path]
runtimeArgs RuntimeHaskell path =
    ["exec", "--", "runhaskell", "-izam-runtime-model/src",
     "tools/trace_bytecode.hs", path]
runtimeArgs RuntimeRust    path = [path]

-- | Parse runtime flag from string
parseRuntime :: String -> Maybe Runtime
parseRuntime "c"       = Just RuntimeC
parseRuntime "haskell" = Just RuntimeHaskell
parseRuntime "rust"    = Just RuntimeRust
parseRuntime _         = Nothing

-- | Compile a Lambda expression to bytecode file
compileToFile :: FilePath -> Lambda -> IO ()
compileToFile path expr = do
    let phr = testCompile expr
    let (code, dataBytes) = emitZAM phr
    writeExecutable path code dataBytes

-- | Run a bytecode file with the chosen runtime
runBytecode :: Runtime -> FilePath -> IO ()
runBytecode rt path = do
    putStrLn $ "Running " ++ path ++ " with " ++ show rt ++ " runtime..."
    callProcess (runtimePath rt) (runtimeArgs rt path)
    putStrLn $ path ++ " finished.\n"

-- | Compile and run a source file
compileAndRun :: Runtime -> FilePath -> IO ()
compileAndRun rt srcPath = do
    putStrLn $ "Compiling " ++ srcPath ++ "..."
    src <- readFile srcPath
    case parse src of
        Left err -> do
            putStrLn $ "Parse error: " ++ err
            exitWith (ExitFailure 1)
        Right expr -> do
            let outPath = srcPath ++ ".byt"
            compileToFile outPath expr
            runBytecode rt outPath

-- | Run built-in examples
runExamples :: Runtime -> IO ()
runExamples rt = do
    -- Example 1: let x = 1 in x + 2
    putStrLn "Running example1 (let x = 1 in x + 2)..."
    compileToFile "test-suite/fixtures/example1.byt" example1
    runBytecode rt "test-suite/fixtures/example1.byt"
    
    -- Example 2: if true then 1 else 2
    putStrLn "Running example2 (if true then 1 else 2)..."
    compileToFile "test-suite/fixtures/example2.byt" example2
    runBytecode rt "test-suite/fixtures/example2.byt"
    
    -- Factorial
    putStrLn "Running factorial..."
    compileToFile "test-suite/fixtures/factorial.byt" factorial
    runBytecode rt "test-suite/fixtures/factorial.byt"

printUsage :: IO ()
printUsage = do
    putStrLn "Usage: zam [OPTIONS] [source_file.ml]"
    putStrLn ""
    putStrLn "Options:"
    putStrLn "  --runtime c|haskell|rust    Choose runtime (default: c)"
    putStrLn "  -h, --help                  Show this help message"
    putStrLn ""
    putStrLn "Examples:"
    putStrLn "  zam                          # Run built-in examples with C runtime"
    putStrLn "  zam data/factorial.ml        # Compile and run with C runtime"
    putStrLn "  zam --runtime rust data/f.ml # Compile and run with Rust runtime"
    putStrLn "  zam --runtime haskell        # Run examples with Haskell model"

-- | Parse command-line arguments, extracting runtime flag and remaining args
parseArgs :: [String] -> (Maybe Runtime, [String])
parseArgs [] = (Nothing, [])
parseArgs ("--runtime" : rtStr : rest) =
    case parseRuntime rtStr of
        Just rt -> (Just rt, rest)
        Nothing -> (Nothing, [])  -- will trigger usage error
parseArgs ("-h" : _) = (Nothing, [])
parseArgs ("--help" : _) = (Nothing, [])
parseArgs args = (Nothing, args)

main :: IO ()
main = do
    args <- getArgs
    let (mbRt, remaining) = parseArgs args

    -- Check for help or invalid runtime flag
    case (mbRt, remaining) of
        (Nothing, []) | not (null args) && head args `notElem` ["-h", "--help"]
            -> if any (== "--runtime") args
               then do
                   putStrLn "Error: Invalid runtime. Use 'c', 'haskell', or 'rust'."
                   exitWith (ExitFailure 1)
               else printUsage
        (Nothing, []) -> printUsage
        _ -> do
            let rt = maybe defaultRuntime id mbRt
            case remaining of
                [] -> runExamples rt
                [srcFile] -> compileAndRun rt srcFile
                _ -> do
                    putStrLn "Error: Too many arguments."
                    printUsage
                    exitWith (ExitFailure 1)
