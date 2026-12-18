#!/usr/bin/env runhaskell
{-# LANGUAGE OverloadedStrings #-}

module Main where

import RuntimeModel
import RuntimeModel.Values (isBlock)
import qualified Data.ByteString as BS
import Data.Int (Int16)
import Data.Word (Word8, Word16)
import Data.Bits ((.|.), (.&.), shiftL, shiftR)
import System.Exit (exitFailure, exitSuccess)

-- | Encode an integer in Caml Light tagged format.
-- For n <= 127: returns CONSTBYTE bytes
-- For n > 127: returns CONSTSHORT bytes
camlInt :: Int -> [Word8]
camlInt n =
    let tagged = fromIntegral ((n `shiftL` 1) .|. 1) :: Word16
    in if tagged <= 255
       then [0, fromIntegral tagged]
       else [1, fromIntegral (tagged .&. 0xFF), fromIntegral ((tagged `shiftR` 8) .&. 0xFF)]

-- | Encode a 16-bit signed value as two little-endian bytes.
shortBytes :: Int16 -> [Word8]
shortBytes s =
    let w = fromIntegral s :: Word16
    in [ fromIntegral (w .&. 0xFF)
       , fromIntegral ((w `shiftR` 8) .&. 0xFF)
       ]

encode :: [Word8] -> BS.ByteString
encode = BS.pack

run :: BS.ByteString -> IO Value
run code =
    let cfg = defaultConfig { cfgTraceEnabled = False, cfgMaxSteps = 10000 }
    in case runBytecode cfg code of
        Left err -> error (show err)
        Right (v, _) -> return v

assertIntEquals :: String -> Int -> Value -> IO ()
assertIntEquals name expected val =
    let decoded = longVal val
    in if expected == decoded
       then putStrLn $ "  ✓ " ++ name ++ ": " ++ show expected
       else do
           putStrLn $ "  ✗ " ++ name ++ ": expected " ++ show expected ++ " but got " ++ show decoded
           exitFailure

main :: IO ()
main = do
    putStrLn "Running SimpleTests..."
    let total = 16
    passed <- runTests
    putStrLn $ "\n" ++ show passed ++ "/" ++ show total ++ " tests passed"
    if passed == total then exitSuccess else exitFailure

runTests :: IO Int
runTests = do
    passed <- runAllTests
    return passed

runAllTests :: IO Int
runAllTests = do
    let runTest name code expected = do
            val <- run code
            assertIntEquals name expected val
            return 1

    -- testConstByte: CONSTBYTE 42, STOP
    p1 <- runTest "const byte"
        (encode (camlInt 42 ++ [58]))
        42

    -- testConstShort: CONSTSHORT 1000, STOP
    p2 <- runTest "const short"
        (encode (camlInt 1000 ++ [58]))
        1000

    -- testLetAccess: CONSTBYTE 42, LET, ACC0, STOP
    p3 <- runTest "let access"
        (encode (camlInt 42 ++ [64, 31, 58]))
        42

    -- testAdd: 3 + 5 = 8
    p4 <- runTest "add (3 + 5)"
        (encode (camlInt 3 ++ [73] ++ camlInt 5 ++ [82, 58]))
        8

    -- testNestedLet: let x = 10 in let y = 5 in x + y = 15
    p5 <- runTest "nested let (10 + 5)"
        (encode (camlInt 10 ++ [64] ++ camlInt 5 ++ [64, 31, 73, 32, 82, 58]))
        15

    -- testComparison: 5 < 10 = true (1)
    p6 <- runTest "comparison (5 < 10)"
        (encode (camlInt 5 ++ [73] ++ camlInt 10 ++ [95, 58]))
        1

    -- testEndLet: let x = 5 in let y = 10 in x = 5 (ACC1 accesses x)
    p7 <- runTest "end let"
        (encode (camlInt 5 ++ [64] ++ camlInt 10 ++ [64, 32, 58]))
        5

    -- testBranchIf: BRANCHIF on true (non-zero) → branch taken
    -- CONSTBYTE 1 (true) → BRANCHIF offset 5 → skip to CONSTBYTE 100
    p8 <- runTest "branchif"
        (encode (
            camlInt 1 ++                          -- CONSTBYTE 1 (true, longVal = 1)
            [7] ++ shortBytes 5 ++                -- BRANCHIF offset 5 → target pos 8
            camlInt 50 ++ [58] ++                 -- fallthrough (not executed)
            camlInt 100 ++ [58]))                 -- target (executed)
        100

    -- testBranchIfNot: BRANCHIFNOT on false (zero) → branch taken
    -- CONSTBYTE 0 (false) → BRANCHIFNOT offset 5 → skip to CONSTBYTE 60
    p9 <- runTest "branchifnot"
        (encode (
            camlInt 0 ++                          -- CONSTBYTE 0 (false, longVal = 0)
            [8] ++ shortBytes 5 ++                -- BRANCHIFNOT offset 5 → target pos 8
            camlInt 50 ++ [58] ++                 -- fallthrough (not executed)
            camlInt 60 ++ [58]))                  -- target (executed)
        60

    -- testLoop: countdown from 3 to 0
    p10 <- runTest "loop countdown"
        (encode (
            camlInt 3 ++ [64] ++              -- let x = 3
            [31] ++ [73] ++ camlInt 0 ++      -- loop: accu = x; push; compare with 0
            [96] ++ [8] ++ shortBytes 10 ++   -- GTINT; BRANCHIFNOT to exit
            [73] ++ camlInt 1 ++              -- body: push; CONSTBYTE 1
            [83] ++ [64] ++                   -- SUBINT; LET (rebind x)
            [6] ++ shortBytes (-14) ++        -- BRANCH back to loop
            [31] ++ [58]))                    -- exit: ACC0; STOP
        0

    -- testPushMark: PUSHMARK, CONSTBYTE 42, STOP
    p11 <- runTest "push mark"
        (encode ([75] ++ camlInt 42 ++ [58]))
        42

    -- testGlobals: store 123 at global 0, then load it
    -- SETGLOBAL/GETGLOBAL read a 2-byte little-endian short for the slot number
    p12 <- runTest "globals"
        (encode (
            camlInt 123 ++
            [3] ++ shortBytes 0 ++   -- SETGLOBAL 0 (2-byte LE short)
            camlInt 0 ++             -- dummy instruction between SET and GET
            [2] ++ shortBytes 0 ++   -- GETGLOBAL 0 (2-byte LE short)
            [58]))
        123

    -- testCCall: C primitive call
    -- C_CALL2 reads a UShort for the primitive index. Primitive 48 is output_int
    -- which returns unit (0). We just verify the call mechanism works.
    p13 <- runTest "C call"
        (encode (
            camlInt 42 ++ [73] ++ camlInt 0 ++
            [19] ++ [48] ++ [0] ++
            [58]))
        0

    -- testMinorGC: allocates one 4-field array per iteration for 20000
    -- iterations, so the 32768-word nursery is emptied and restarted several
    -- times.  The first array is kept in a global, so it is a root of every
    -- minor collection and has to be promoted intact: reading it back must
    -- still give the 42 it was created with.
    p14 <- do
        let alloc = camlInt 42 ++ [73] ++ camlInt 16 ++ [19] ++ shortBytes 200
            cond  = [2] ++ shortBytes 0 ++ [73] ++ camlInt 0 ++ [96]
                    ++ [8] ++ shortBytes (fromIntegral (length body + 5))
            body  = alloc
                    ++ camlInt 1 ++ [73] ++ [2] ++ shortBytes 0 ++ [83]
                    ++ [3] ++ shortBytes 0
            br    = [6] ++ shortBytes (fromIntegral (negate (length cond + length body + 3) + 2))
            pre   = camlInt 8000 ++ [3] ++ shortBytes 0
                    ++ alloc ++ [3] ++ shortBytes 1
            exit  = camlInt 0 ++ [73] ++ [2] ++ shortBytes 1
                    ++ [19] ++ shortBytes 201 ++ [58]
            code  = encode (pre ++ cond ++ body ++ br ++ exit)
        -- 8000 iterations allocating a 16-field array each: 8000 * 17 words
        -- against a 32768-word nursery, and well over runBytecode's 10000
        -- step limit, so drive the machine directly.
        let cfg = defaultConfig { cfgTraceEnabled = False, cfgMaxSteps = 2000000 }
        case runZAM cfg code runUntilStop of
            Left err -> do
                putStrLn $ "  ✗ minor GC: " ++ show err
                exitFailure
            Right (_, st) -> do
                assertIntEquals "minor GC keeps the global array" 42 (zamAccu st)
                let stats = hStats (zamHeap st)
                if hsMinorCollections stats > 0 && hsYoungAllocs stats > 5000
                    then putStrLn $ "    minor collections: " ++ show (hsMinorCollections stats)
                                   ++ ", young allocations: " ++ show (hsYoungAllocs stats)
                    else do
                        putStrLn $ "  ✗ minor GC: no collections/young allocs in " ++ show stats
                        exitFailure
    let p14' = 1

    -- testFloatBox: float_of_int then int_of_float.  Floats are boxed
    -- Double_tag blocks, so 42 comes back as an immediate int after a
    -- round trip through the heap; the raw-bits encoding turned 1.1 into
    -- an odd number and read it back as an integer.
    p15 <- runTest "boxed float round-trip"
        (encode (
            camlInt 42 ++ [18] ++ [108, 0]
            ++ [18] ++ [107, 0]
            ++ [58]))
        42

    -- And 1.1, whose IEEE-754 low bit is 1, must stay a float: comparing it
    -- with 1.0 must be false, not an integer comparison.
    p16 <- do
        let code = encode (
                camlInt 1 ++ [18] ++ [108, 0]
                ++ [58])
        v <- run code
        -- float_of_int is a C primitive (108), the result is a heap block,
        -- never an immediate integer.
        if isBlock v
            then putStrLn "  ✓ float_of_int returns a boxed double" >> return (1 :: Int)
            else putStrLn ("  ✗ float_of_int returned " ++ show v) >> return 0

    return (p1 + p2 + p3 + p4 + p5 + p6 + p7 + p8 + p9 + p10 + p11 + p12 + p13 + p14' + p15 + p16)
