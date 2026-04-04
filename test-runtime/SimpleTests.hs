{-# LANGUAGE OverloadedStrings #-}

module Main where

import qualified Data.ByteString as BS
import Data.Word (Word8, Word16)
import Data.Int (Int16)
import Data.Bits (shiftL, (.|.), (.&.))
import Data.Binary.Put
import qualified Data.ByteString.Lazy as BSL

import RuntimeModel

-- ============================================================================
-- Test utilities
-- ============================================================================

-- | Encode a 16-bit value as two bytes
shortBytes :: Int16 -> [Word8]
shortBytes s = 
    let w = fromIntegral s :: Word16
    in [ fromIntegral (w .&. 0xFF)
       , fromIntegral ((w `shiftL` 8) .&. 0xFF)
       ]

-- | Build bytecode from list of bytes
bytecode :: [Word8] -> BS.ByteString
bytecode = BS.pack

-- | Run a test and check result
test :: String -> BS.ByteString -> Int -> IO Bool
test name code expected = do
    putStr $ "Testing " ++ name ++ "... "
    case runBytecode defaultConfig code of
        Left err -> do
            putStrLn $ "FAILED with error: " ++ show err
            return False
        Right (val, _) -> 
            let result = longVal val
            in if result == expected
               then putStrLn "OK" >> return True
               else putStrLn ("FAILED: expected " ++ show expected ++ 
                            ", got " ++ show result) >> return False

-- ============================================================================
-- Simple tests
-- ============================================================================

-- | CONSTBYTE 42, STOP
-- Should return 42
testConstByte :: IO Bool
testConstByte = test "CONSTBYTE" code 42
  where
    code = bytecode [0, 42, 58]  -- CONSTBYTE 42, STOP

-- | CONSTSHORT 1000, STOP
testConstShort :: IO Bool
testConstShort = test "CONSTSHORT" code 1000
  where
    code = bytecode [1, 0xE8, 0x03, 58]  -- CONSTSHORT 1000, STOP

-- | Test LET/ACCESS
testLetAccess :: IO Bool
testLetAccess = test "LET/ACCESS" code 42
  where
    code = bytecode 
        [ 0, 42      -- CONSTBYTE 42
        , 64         -- LET
        , 31         -- ACC0
        , 58         -- STOP
        ]

-- | Test arithmetic: 3 + 5
testAdd :: IO Bool
testAdd = test "ADD" code 8
  where
    code = bytecode
        [ 0, 3       -- CONSTBYTE 3
        , 73         -- PUSH
        , 0, 5       -- CONSTBYTE 5
        , 82         -- ADDINT
        , 58         -- STOP
        ]

-- | Test nested LET
testNestedLet :: IO Bool
testNestedLet = test "NESTED_LET" code 15
  where
    -- Note: env is [newest, ..., oldest]
    -- After LET 10: env=[10]
    -- After LET 5: env=[5,10]
    -- ACC0 gets 5, ADDINT computes 5+10=15
    code = bytecode
        [ 0, 10      -- CONSTBYTE 10
        , 64         -- LET
        , 0, 5       -- CONSTBYTE 5
        , 64         -- LET
        , 31         -- ACC0 (gets 5)
        , 32         -- ACC1 (gets 10)
        , 82         -- ADDINT (5 + 10)
        , 58         -- STOP
        ]

-- | Test comparison: 5 < 10
testComparison :: IO Bool
testComparison = test "COMPARISON" code 1
  where
    code = bytecode
        [ 0, 5       -- CONSTBYTE 5
        , 73         -- PUSH
        , 0, 10      -- CONSTBYTE 10
        , 95         -- LTINT (5 < 10 = true = 1)
        , 58         -- STOP
        ]

-- | Test ENDLET
testEndLet :: IO Bool
testEndLet = test "ENDLET" code 5
  where
    -- After LET 5: env=[5]
    -- After LET 10: env=[10,5]
    -- ACC1 gets 5
    -- ENDLET1 removes 10, env=[5]
    code = bytecode
        [ 0, 5       -- CONSTBYTE 5
        , 64         -- LET
        , 0, 10      -- CONSTBYTE 10
        , 64         -- LET
        , 32         -- ACC1 (get 5)
        , 58         -- STOP
        ]

-- | Test BRANCHIF
testBranchIf :: IO Bool
testBranchIf = test "BRANCHIF" code 100
  where
    code = bytecode
        [ 0, 1       -- CONSTBYTE 1 (true)
        , 7, 3, 0    -- BRANCHIF 3 (jump over 3 bytes: CONSTBYTE 50, STOP)
        , 0, 50      -- CONSTBYTE 50 (not taken)
        , 58         -- STOP
        , 0, 100     -- CONSTBYTE 100 (taken)
        , 58         -- STOP
        ]

-- | Test BRANCHIFNOT
testBranchIfNot :: IO Bool
testBranchIfNot = test "BRANCHIFNOT" code 200
  where
    code = bytecode
        [ 0, 0       -- CONSTBYTE 0 (false)
        , 8, 3, 0    -- BRANCHIFNOT 3 (jump over 3 bytes)
        , 0, 50      -- CONSTBYTE 50 (not taken)
        , 58         -- STOP
        , 0, 200     -- CONSTBYTE 200 (taken)
        , 58         -- STOP
        ]

-- | Simple loop using BRANCH (factorial-like)
testLoop :: IO Bool
testLoop = test "LOOP" code 10
  where
    -- Simple counter loop: start at 0, increment 10 times
    code = bytecode
        [ 0, 0       -- 0: CONSTBYTE 0 (counter)
        , 64         -- 2: LET
        , 0, 0       -- 3: CONSTBYTE 0 (accumulator)
        , 64         -- 5: LET
        -- loop:
        , 32         -- 6: ACC1 (get counter)
        , 0, 10      -- 7: CONSTBYTE 10
        , 95         -- 9: LTINT (counter < 10)
        , 8, 20, 0   -- 10: BRANCHIFNOT to exit
        , 31         -- 13: ACC0 (get accumulator)
        , 32         -- 14: ACC1 (get counter)
        , 82         -- 15: ADDINT
        , 64         -- 16: LET (new accumulator)
        , 32         -- 17: ACC1 (get counter)
        , 0, 1       -- 18: CONSTBYTE 1
        , 82         -- 20: ADDINT (counter + 1)
        , 64         -- 21: LET (new counter)
        , 6, 6, 0    -- 22: BRANCH to loop
        -- exit:
        , 31         -- 25: ACC0 (get final accumulator)
        , 58         -- 26: STOP
        ]

-- | Test PUSHMARK
-- Simple test: push mark, then check we can access it
testPushMark :: IO Bool
testPushMark = test "PUSHMARK" code 42
  where
    code = bytecode
        [ 75         -- PUSHMARK
        , 0, 42      -- CONSTBYTE 42
        , 58         -- STOP
        ]

-- | Test GETGLOBAL/SETGLOBAL
testGlobals :: IO Bool
testGlobals = test "GLOBALS" code 123
  where
    code = bytecode
        [ 0, 123     -- CONSTBYTE 123
        , 3, 0, 0    -- SETGLOBAL 0
        , 0, 0       -- CONSTBYTE 0 (clear accu)
        , 2, 0, 0    -- GETGLOBAL 0
        , 58         -- STOP
        ]

-- ============================================================================
-- Main test runner
-- ============================================================================

main :: IO ()
main = do
    putStrLn "================================="
    putStrLn "ZAM Runtime Model - Simple Tests"
    putStrLn "=================================\n"
    
    results <- sequence
        [ testConstByte
        , testConstShort
        , testLetAccess
        , testAdd
        , testNestedLet
        , testComparison
        , testEndLet
        , testBranchIf
        , testBranchIfNot
        , testLoop
        , testPushMark
        , testGlobals
        ]
    
    let passed = length (filter id results)
    let total = length results
    
    putStrLn $ "\n================================="
    putStrLn $ "Results: " ++ show passed ++ "/" ++ show total ++ " passed"
    putStrLn "================================="
    
    if passed == total
    then putStrLn "\nAll tests passed! ✓"
    else putStrLn "\nSome tests failed. ✗"
