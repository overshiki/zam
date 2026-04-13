module Main where

import System.Environment (getArgs)
import System.Process (callProcess)
import System.Exit (exitWith, ExitCode(..))
import qualified Data.ByteString as BS

import ZAM
import Emit
import Parser (parse)

-- RuntimeModel imports for Haskell runtimes
import qualified RuntimeModel as RM
import RuntimeModel.Common.Types
import RuntimeModel.Common.API
import RuntimeModel.Verified

-- | Which runtime to use for executing bytecode
data Runtime = RuntimeC | RuntimeHaskell | RuntimeRust
    deriving (Eq, Show)

-- | Variant of Haskell runtime
data HaskellVariant = Handwritten | AgdaExtracted
    deriving (Eq, Show)

-- | Runtime configuration including Haskell variant
data RuntimeConfig = RuntimeConfig {
    rcRuntime :: Runtime,
    rcHaskellVariant :: HaskellVariant
}

-- | Default runtime (C, for compatibility)
defaultRuntimeConfig :: RuntimeConfig
defaultRuntimeConfig = RuntimeConfig RuntimeC Handwritten

-- | Path to each runtime executable (for C and Rust)
runtimePath :: RuntimeConfig -> FilePath
runtimePath (RuntimeConfig RuntimeC _)         = "zam-runtime-c/camlrun"
runtimePath (RuntimeConfig RuntimeRust _)      = "target/release/zamrun"
runtimePath (RuntimeConfig RuntimeHaskell _)   = ""  -- Not used, library called directly

-- | Parse runtime flag from string
parseRuntime :: String -> Maybe Runtime
parseRuntime "c"       = Just RuntimeC
parseRuntime "haskell" = Just RuntimeHaskell
parseRuntime "rust"    = Just RuntimeRust
parseRuntime _         = Nothing

-- | Parsed command-line arguments
data ParsedArgs = ParsedArgs {
    paRuntime :: Maybe Runtime,
    paAgda :: Bool,
    paRemaining :: [String]
}

-- | Parse command-line arguments
parseArgs :: [String] -> ParsedArgs
parseArgs = go (ParsedArgs Nothing False [])
  where
    go acc [] = acc { paRemaining = reverse (paRemaining acc) }
    go acc ("--runtime" : rtStr : rest) =
        case parseRuntime rtStr of
            Just rt -> go (acc { paRuntime = Just rt }) rest
            Nothing -> acc { paRemaining = reverse (paRemaining acc) ++ ("--runtime":rtStr:rest) }
    go acc ("--agda" : rest) =
        go (acc { paAgda = True }) rest
    go acc ("-h" : rest) = 
        go (acc { paRemaining = ["-h"] }) rest
    go acc ("--help" : rest) = 
        go (acc { paRemaining = ["--help"] }) rest
    go acc (x : rest) = go (acc { paRemaining = x : paRemaining acc }) rest

-- | Validate runtime configuration
validateConfig :: ParsedArgs -> Either String RuntimeConfig
validateConfig (ParsedArgs mbRt useAgda remaining)
    | useAgda && rt /= RuntimeHaskell = 
        Left "Error: --agda flag can only be used with --runtime haskell"
    | otherwise = Right $ RuntimeConfig rt variant
  where
    rt = maybe RuntimeC id mbRt
    variant = if useAgda then AgdaExtracted else Handwritten

-- | Compile a Lambda expression to bytecode file
compileToFile :: FilePath -> Lambda -> IO ()
compileToFile path expr = do
    let phr = testCompile expr
    let (code, dataBytes) = emitZAM phr
    writeExecutable path code dataBytes

-- | Run a bytecode file with the chosen runtime
runBytecode :: RuntimeConfig -> FilePath -> IO ()
runBytecode cfg path = do
    let rt = rcRuntime cfg
    let variant = rcHaskellVariant cfg
    let runtimeName = case rt of
            RuntimeC -> "C"
            RuntimeHaskell -> case variant of
                Handwritten -> "Haskell (handwritten)"
                AgdaExtracted -> "Haskell (Agda-extracted)"
            RuntimeRust -> "Rust"
    putStrLn $ "Running " ++ path ++ " with " ++ runtimeName ++ " runtime..."
    
    case rt of
        RuntimeHaskell -> runHaskellRuntime variant path
        _ -> callProcess (runtimePath cfg) [path]
    
    putStrLn $ path ++ " finished.\n"

-- | Run using Haskell runtime (handwritten or Agda) via library API
runHaskellRuntime :: HaskellVariant -> FilePath -> IO ()
runHaskellRuntime variant path = do
    code <- BS.readFile path
    case variant of
        Handwritten -> do
            let cfg = RM.defaultConfig { RM.cfgTraceEnabled = False }
            case RM.runZAM cfg code (RM.runUntilStop >> RM.getResult) of
                Left err -> do
                    putStrLn $ "Error: " ++ show err
                    exitWith (ExitFailure 1)
                Right (val, _traces) -> do
                    putStrLn $ "Result: " ++ show val
        AgdaExtracted -> do
            let rt = verifiedRuntime
                state = runtimeInitialState rt (BS.unpack code)
            result <- runtimeRun rt state
            case result of
                Left err -> do
                    putStrLn $ "Error: " ++ ppError err
                    exitWith (ExitFailure 1)
                Right finalState -> do
                    putStrLn $ "Result: " ++ ppValue (zamAccu finalState)

-- | Compile and run a source file
compileAndRun :: RuntimeConfig -> FilePath -> IO ()
compileAndRun cfg srcPath = do
    putStrLn $ "Compiling " ++ srcPath ++ "..."
    src <- readFile srcPath
    case parse src of
        Left err -> do
            putStrLn $ "Parse error: " ++ err
            exitWith (ExitFailure 1)
        Right expr -> do
            let outPath = srcPath ++ ".byt"
            compileToFile outPath expr
            runBytecode cfg outPath

-- | Run built-in examples
runExamples :: RuntimeConfig -> IO ()
runExamples cfg = do
    -- Example 1: let x = 1 in x + 2
    putStrLn "Running example1 (let x = 1 in x + 2)..."
    compileToFile "test-suite/fixtures/example1.byt" example1
    runBytecode cfg "test-suite/fixtures/example1.byt"
    
    -- Example 2: if true then 1 else 2
    putStrLn "Running example2 (if true then 1 else 2)..."
    compileToFile "test-suite/fixtures/example2.byt" example2
    runBytecode cfg "test-suite/fixtures/example2.byt"
    
    -- Factorial
    putStrLn "Running factorial..."
    compileToFile "test-suite/fixtures/factorial.byt" factorial
    runBytecode cfg "test-suite/fixtures/factorial.byt"

printUsage :: IO ()
printUsage = do
    putStrLn "Usage: zam [OPTIONS] [source_file.ml]"
    putStrLn ""
    putStrLn "Options:"
    putStrLn "  --runtime c|haskell|rust    Choose runtime (default: c)"
    putStrLn "  --agda                      Use Agda-extracted Haskell runtime"
    putStrLn "                              (only valid with --runtime haskell)"
    putStrLn "  -h, --help                  Show this help message"
    putStrLn ""
    putStrLn "Examples:"
    putStrLn "  zam                              # Run built-in examples with C runtime"
    putStrLn "  zam data/factorial.ml            # Compile and run with C runtime"
    putStrLn "  zam --runtime rust data/f.ml     # Compile and run with Rust runtime"
    putStrLn "  zam --runtime haskell data/f.ml  # Compile and run with Haskell (handwritten)"
    putStrLn "  zam --runtime haskell --agda f.ml# Compile and run with Haskell (Agda)"

main :: IO ()
main = do
    args <- getArgs
    let parsed = parseArgs args

    -- Check for help
    if paRemaining parsed == ["-h"] || paRemaining parsed == ["--help"]
        then printUsage
        else case validateConfig parsed of
            Left err -> do
                putStrLn err
                exitWith (ExitFailure 1)
            Right cfg -> do
                let remaining = paRemaining parsed
                case remaining of
                    [] -> runExamples cfg
                    [srcFile] -> compileAndRun cfg srcFile
                    _ -> do
                        putStrLn "Error: Too many arguments."
                        printUsage
                        exitWith (ExitFailure 1)
