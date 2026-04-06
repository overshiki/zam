#!/bin/bash
# Run differential test between Haskell model and C runtime

set -e

TEST_FILE="${1:-test-suite/fixtures/example1.byt}"
HS_TRACE="/tmp/haskell.trace"
C_TRACE="/tmp/c.trace"

echo "=========================================="
echo "Differential Test: $TEST_FILE"
echo "=========================================="
echo ""

# Build tools
echo "Building tools..."
cabal build runtime-model trace-compare -v0

# Run Haskell model
echo "Running Haskell model..."
cabal exec -- runhaskell test-runtime/TestFile.hs "$TEST_FILE" 2>&1 | tail -5
# Haskell trace is already written to /tmp/haskell.trace by TestFile.hs

# Run C runtime
echo "Running C runtime..."
rm -f "$C_TRACE"
ZAM_TRACE="$C_TRACE" ./runtime/camlrun "$TEST_FILE"

# Compare traces
echo ""
echo "Comparing traces..."
if cabal exec trace-compare -- "$HS_TRACE" "$C_TRACE"; then
    echo ""
    echo "✓ Differential test PASSED"
    exit 0
else
    echo ""
    echo "✗ Differential test FAILED"
    exit 1
fi
