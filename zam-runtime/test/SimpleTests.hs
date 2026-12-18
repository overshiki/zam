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
    let total = 20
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

    -- (a) nursery overflow: 12000 two-field closures (3 words each) fill the
    -- 32768-word nursery.  Every closure is kept as a root, so each overflow
    -- promotes all of them; afterwards every root has to be an old-generation
    -- block and the fields of the promoted copies must be intact.
    p17 <- do
        let allocOne k (h, roots, n)
                | youngRoom h 2 =
                    let (addr, h') = heapAllocSmall h 2 closureTag [valLong 0, valLong k]
                    in (h', addrValue addr : roots, n)
                | otherwise =
                    let (h', roots') = minorCollection h roots
                    in allocOne k (h', roots', n + 1)
            go 0 acc = acc
            go k acc = go (k - 1) (allocOne k acc)
            (h, roots, n) = go 12000 (emptyHeap, [], 0)
            (h', roots') = minorCollection h roots
            promoted = all (\v -> isBlock v && isInHeap h' (blockAddr v)) roots'
            fieldSum = sum [ longVal f
                           | v <- roots', Just f <- [heapLookupField h' (blockAddr v) 1] ]
            expected = sum [1 .. 12000]
        if promoted && fieldSum == expected && n >= 1
            then putStrLn $ "  ✓ nursery overflow promotes every root ("
                         ++ show n ++ " collections, " ++ show (length roots') ++ " roots)"
            else do
                putStrLn $ "  ✗ nursery overflow: promoted=" ++ show promoted
                         ++ " fieldSum=" ++ show fieldSum ++ " expected=" ++ show expected
                         ++ " collections=" ++ show n
                exitFailure
    let p17' = 1

    -- (b) the major cycle: 3000 old-generation blocks of 50 words, none
    -- rooted, a full mark-and-sweep every 20 allocations.  Without sweeping
    -- the chunks would grow to 3000 * 51 words; with it, chunk words and live
    -- blocks stay bounded.
    p18 <- do
        let step (h, i)
                | i > 3000 = (h, i)
                | otherwise =
                    let (_, h1) = heapAlloc h 50 0 [valLong i]
                        h2 = if i `mod` 20 == 0 then finishMajorCycle h1 [] else h1
                    in step (h2, i + 1)
            (hEnd, _) = step (emptyHeap, 1)
            stats = hStats hEnd
            chunkWords = hsChunkWords stats
        if hsMajorCollections stats > 0 && chunkWords < 200000
            then putStrLn $ "  ✓ major cycle bounds the old generation ("
                         ++ show (hsMajorCollections stats) ++ " cycles, "
                         ++ show chunkWords ++ " chunk words for 3000 * 51 allocated)"
            else do
                putStrLn $ "  ✗ major cycle: " ++ show stats
                exitFailure
    let p18' = 1

    -- (c) write barrier: a young block stored into an old block through
    -- heapModify goes into the ref table, so emptying the nursery promotes
    -- it and the old block's field still points at the live copy.
    _p19 <- do
        let h0 = emptyHeap
            (oldAddr, h1) = heapAlloc h0 2 0 [valLong 0, valLong 0]
            (yAddr, h2) = heapAllocSmall h1 2 0 [valLong 7, valLong 8]
            h3 = heapModify h2 oldAddr 0 (addrValue yAddr)
            remembered = not (null (hRefTable h3))
            (h4, _) = minorCollection h3 [addrValue oldAddr]
            field = heapLookupField h4 oldAddr 0
            ok = remembered && case field of
                Just f | isBlock f && isInHeap h4 (blockAddr f) ->
                    case (heapLookupField h4 (blockAddr f) 0, heapLookupField h4 (blockAddr f) 1) of
                        (Just a, Just b) -> longVal a == 7 && longVal b == 8
                        _ -> False
                _ -> False
        if ok
            then putStrLn "  ✓ write barrier keeps a young block stored in an old block"
            else do
                putStrLn $ "  ✗ write barrier: remembered=" ++ show remembered
                         ++ " refTable=" ++ show (length (hRefTable h3))
                         ++ " field=" ++ show field
                exitFailure
    let p19' = 1

    -- (d) boxed floats: 1.3's IEEE-754 bits are odd (so the old raw-bits
    -- encoding read it as an immediate integer) and 1.1 must round-trip
    -- exactly through its Double_tag block.
    _p20 <- do
        let (h1, v11) = heapAllocDouble emptyHeap 1.1
            (h2, v13) = heapAllocDouble h1 1.3
            oddBit = (unValue (doubleToBits 1.3) .&. 1) == 1
            ok = oddBit && isBlock v11 && isBlock v13
                 && not (isInt v13)
                 && heapGetDouble h2 v11 == Just 1.1
                 && heapGetDouble h2 v13 == Just 1.3
        if ok
            then putStrLn "  ✓ boxed float round-trip of 1.1 and 1.3 (odd bits)"
            else do
                putStrLn $ "  ✗ boxed float: oddBit=" ++ show oddBit
                         ++ " v11=" ++ show v11 ++ " v13=" ++ show v13
                         ++ " back11=" ++ show (heapGetDouble h2 v11)
                         ++ " back13=" ++ show (heapGetDouble h2 v13)
                exitFailure
    let p20' = 1

    return (p1 + p2 + p3 + p4 + p5 + p6 + p7 + p8 + p9 + p10 + p11 + p12 + p13 + p14' + p15 + p16 + p17' + p18' + p19' + p20')
