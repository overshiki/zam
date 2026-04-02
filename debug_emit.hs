{-# LANGUAGE RecordWildCards #-}
import ZAM
import Emit
import qualified Data.Map as M
import qualified Data.ByteString as BS

main :: IO ()
main = do
    putStrLn "=== example1 (let x = 1 in x + 2) ==="
    let phr1 = testCompile example1
    print phr1
    putStrLn "\n=== Compiled code bytes ==="
    let (code1, data1) = emitZAM phr1
    putStrLn $ "Code size: " ++ show (BS.length code1)
    putStrLn $ "Code hex: " ++ concatMap (\b -> printf "%02x " b) (BS.unpack code1)
    putStrLn $ "Data size: " ++ show (BS.length data1)
    where
        printf fmt = let fmt' = fmt :: String in \b -> if b < 16 then "0" ++ showHex b "" else showHex b ""
        showHex = showIntAtBase 16 ("0123456789abcdef" !!)
