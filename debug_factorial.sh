#!/bin/bash
set -e

# Build compiler
cabal build 2>&1 | tail -5

# Generate factorial bytecode
rm -f factorial.byt
./dist-newstyle/build/x86_64-linux/ghc-9.6.7/zam-0.1.0.0/x/zam/build/zam/zam factorial.byt 2>&1 | head -10

# Show the bytecode hexdump
echo "=== Bytecode ==="
xxd factorial.byt | head -10

# Show the ZAM instructions
echo ""
echo "=== ZAM Instructions ==="
cabal repl 2>&1 << 'HASKELL'
import ZAM
let phr = testCompile factorial
putStrLn "Init:"
mapM_ print (kphInit phr)
putStrLn "\nFunctions:"
mapM_ print (kphFcts phr)
:quit
HASKELL
