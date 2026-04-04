#!/bin/bash

# Differential testing script: Compare Haskell model vs C runtime

set -e

ZAM_DIR="/home/le/lang/haskell/zam"
HASKELL_TRACE="/tmp/haskell.trace"
C_TRACE="/tmp/c.trace"
BYTECODE="$1"

if [ -z "$BYTECODE" ]; then
    echo "Usage: $0 <bytecode-file>"
    echo "Example: $0 data/factorial.ml.byt"
    exit 1
fi

if [ ! -f "$BYTECODE" ]; then
    echo "Error: Bytecode file not found: $BYTECODE"
    exit 1
fi

echo "========================================="
echo "Differential Test: Haskell vs C Runtime"
echo "========================================="
echo "Bytecode: $BYTECODE"
echo ""

# Generate Haskell trace
echo "Running Haskell model..."
cd "$ZAM_DIR"
cabal exec -- ghc -e "
import RuntimeModel
import qualified Data.ByteString as BS
import System.IO

main = do
    code <- BS.readFile \"$BYTECODE\"
    let cfg = defaultConfig { cfgTraceEnabled = True }
    case runBytecode cfg code of
        Left err -> putStrLn (\"Error: \" ++ show err)
        Right (val, traces) -> do
            writeFile \"$HASKELL_TRACE\" (unlines (map show (reverse traces)))
            putStrLn (\"Result: \" ++ show val)
" 2>/dev/null

if [ ! -f "$HASKELL_TRACE" ]; then
    echo "Error: Haskell trace not generated"
    exit 1
fi

# Generate C trace
echo "Running C runtime..."
cd "$ZAM_DIR"
rm -f "$C_TRACE"
ZAM_TRACE="$C_TRACE" ./runtime/camlrun "$BYTECODE" 2>/dev/null || true

if [ ! -f "$C_TRACE" ]; then
    echo "Error: C trace not generated"
    exit 1
fi

# Compare traces
echo ""
echo "Comparing traces..."
cabal exec trace-compare -- "$HASKELL_TRACE" "$C_TRACE"
