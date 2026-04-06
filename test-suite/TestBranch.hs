#!/usr/bin/env runhaskell
{-# LANGUAGE OverloadedStrings #-}

module Main where

import RuntimeModel
import qualified Data.ByteString as BS
import Data.Int (Int16)
import Data.Word (Word16)
import Data.Bits ((.|.), (.&.), shiftL, shiftR)

-- | Encode an integer in Caml Light tagged format.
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

main :: IO ()
main = do
    -- Branch test: BRANCHIF on false value should NOT take the branch.
    -- Push true (1) then false (0). BRANCHIF checks accu.
    -- Since accu = false (0), branch NOT taken → execute CONSTBYTE 99.
    let code = BS.pack (
            camlInt 1 ++              -- CONSTBYTE 1 (true - pushed, not used)
            [73] ++                   -- PUSH
            camlInt 0 ++              -- CONSTBYTE 0 (false - in accu)
            [7] ++ shortBytes 2 ++    -- BRANCHIF offset 2 → to CONSTBYTE 99
            camlInt 50 ++             -- CONSTBYTE 50 (would execute if branch taken)
            [58] ++                   -- STOP
            camlInt 99 ++             -- CONSTBYTE 99 (target - should execute)
            [58]                      -- STOP
            )
    let cfg = defaultConfig { cfgTraceEnabled = True }
    putStrLn "Running branch test..."
    case runBytecode cfg code of
        Left err -> putStrLn $ "Error: " ++ show err
        Right (val, traces) -> do
            putStrLn $ "Result: " ++ show val
            putStrLn "Trace:"
            mapM_ print traces
