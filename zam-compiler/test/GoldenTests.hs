-- | End-to-end golden tests.
--
-- Each test compiles a source file from @data/@ with the zam compiler
-- (parse, compile, emit) and executes the resulting bytecode in-process
-- with the Haskell RuntimeModel, asserting the final accumulator value.
module Main (main) where

import System.Directory (doesFileExist, getCurrentDirectory)
import System.Exit (exitFailure, exitSuccess)
import System.FilePath ((</>), takeDirectory)
import System.IO (hPutStrLn, stderr)

import Emit (emitZAM)
import Parser (parse)
import qualified RuntimeModel as RM
import RuntimeModel (isInt, longVal, assembleBytecode)
import ZAM (testCompile)

-- | @(source file under data/, expected integer result)@.
goldenTests :: [(String, Int)]
goldenTests =
    [ ("factorial.ml", 120)
    , ("ifelse.ml", 42)
    , ("arith.ml", 16)
    , ("fun.ml", 11)
    , ("power.ml", 1024)
    , ("gaussian.ml", 699)
    -- Regression for the curried two-argument call crash (roadmap item 8).
    , ("add.ml", 7)
    ]

-- | Walk up from the current directory until @data/factorial.ml@ is found.
findRepoRoot :: IO FilePath
findRepoRoot = do
    cwd <- getCurrentDirectory
    go cwd
  where
    go dir = do
        exists <- doesFileExist (dir </> "data" </> "factorial.ml")
        if exists
            then return dir
            else
                let parent = takeDirectory dir
                in if parent == dir
                    then do
                        hPutStrLn stderr "golden-tests: cannot locate repository root (data/factorial.ml)"
                        exitFailure
                    else go parent

-- | Compile and run one golden test; print a line and return True on success.
runGolden :: FilePath -> (String, Int) -> IO Bool
runGolden root (name, expected) = do
    src <- readFile (root </> "data" </> name)
    case parse src of
        Left err -> do
            putStrLn $ "  FAIL " ++ name ++ ": parse error: " ++ err
            return False
        Right expr -> do
            let (code, globalData) = emitZAM (testCompile expr)
            -- Assemble the full .byt image (code ++ globals ++ trailer) so the
            -- global data section is exercised too.
            let bytes = assembleBytecode code globalData
            let cfg = RM.defaultConfig { RM.cfgTraceEnabled = False }
            case RM.runBytecodeFile cfg bytes (RM.runUntilStop >> RM.getResult) of
                Left err -> do
                    putStrLn $ "  FAIL " ++ name ++ ": " ++ show err
                    return False
                Right (val, _state)
                    | isInt val && longVal val == expected -> do
                        putStrLn $ "  ok   " ++ name ++ " = " ++ show expected
                        return True
                    | otherwise -> do
                        putStrLn $ "  FAIL " ++ name ++ ": expected I#"
                            ++ show expected ++ ", got " ++ show val
                        return False

main :: IO ()
main = do
    root <- findRepoRoot
    putStrLn "Running golden tests (compile data/*.ml, run in-process)..."
    results <- mapM (runGolden root) goldenTests
    let passed = length (filter id results)
        total = length goldenTests
    putStrLn $ show passed ++ "/" ++ show total ++ " golden tests passed"
    if passed == total then exitSuccess else exitFailure
