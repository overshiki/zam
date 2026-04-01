module Main where

import System.Process (callProcess)
import ZAM
import Emit

main :: IO ()
main = do
    putStrLn "Compiling example1 (let x = 1 in x + 2)..."
    let phr1 = testCompile example1
    let (code1, data1) = emitZAM phr1
    writeExecutable "example1.byt" code1 data1
    putStrLn "Running example1.byt..."
    callProcess "runtime/camlrun" ["example1.byt"]
    putStrLn "example1 finished.\n"

    putStrLn "Compiling example2 (if true then 1 else 2)..."
    let phr2 = testCompile example2
    let (code2, data2) = emitZAM phr2
    writeExecutable "example2.byt" code2 data2
    putStrLn "Running example2.byt..."
    callProcess "runtime/camlrun" ["example2.byt"]
    putStrLn "example2 finished.\n"

    putStrLn "Compiling factorial..."
    let phr3 = testCompile factorial
    let (code3, data3) = emitZAM phr3
    writeExecutable "factorial.byt" code3 data3
    putStrLn "Running factorial.byt..."
    callProcess "runtime/camlrun" ["factorial.byt"]
    putStrLn "factorial finished.\n"
