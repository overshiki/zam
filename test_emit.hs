{-# LANGUAGE RecordWildCards #-}
import ZAM
import Emit
import qualified Data.Map as M
import qualified Data.ByteString as BS
import Control.Monad.State
import Control.Monad.Reader

main :: IO ()
main = do
    let phr = testCompile example2
    putStrLn $ "Phrase init: " ++ show (kphInit phr)
    putStrLn $ "Phrase fcts: " ++ show (kphFcts phr)
    
    let code = kphInit phr ++ kphFcts phr
    putStrLn $ "\nFull code: " ++ show code
    
    -- Trace emission manually
    let slotMap = collectSlots code
    putStrLn $ "\nSlot map: " ++ show slotMap
    
    let (_, finalState) = runState (runReaderT (emitPhraseWithStop phr) slotMap) emptyEmitState
    putStrLn $ "\nFinal position: " ++ show (esPos finalState)
    putStrLn $ "Final bytes: " ++ show (M.toList $ esBytes finalState)
    putStrLn $ "\nCode hex: " ++ concatMap (\i -> let b = M.findWithDefault 0 i (esBytes finalState) in if b < 16 then "0" ++ showHex b else showHex b) [0..esPos finalState - 1]
    where
        showHex n 
            | n < 16    = ["0123456789abcdef" !! n]
            | otherwise = showHex (n `div` 16) ++ ["0123456789abcdef" !! (n `mod` 16)]
