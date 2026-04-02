import ZAM
import Emit
import qualified Data.Map as M
import qualified Data.ByteString as BS

main = do
    let phr = testCompile example1
    putStrLn $ "Phrase: " ++ show phr
    putStrLn $ "kphInit: " ++ show (kphInit phr)
    putStrLn $ "kphFcts: " ++ show (kphFcts phr)
    putStrLn $ "kphRec: " ++ show (kphRec phr)
    
    let (code, data_) = emitZAM phr
    putStrLn $ "\nCode bytes: " ++ show (BS.unpack code)
    putStrLn $ "Code hex: " ++ concat [if b < 16 then "0" ++ showHex b else showHex b | b <- BS.unpack code]
    where
        showHex n = case n of
            0 -> "0"
            1 -> "1"
            2 -> "2"
            3 -> "3"
            4 -> "4"
            5 -> "5"
            6 -> "6"
            7 -> "7"
            8 -> "8"
            9 -> "9"
            10 -> "a"
            11 -> "b"
            12 -> "c"
            13 -> "d"
            14 -> "e"
            15 -> "f"
            _ -> showHex (n `div` 16) ++ showHex (n `mod` 16)
