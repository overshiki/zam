#!/bin/bash
# Performance benchmark: Haskell vs C runtime
# Measures execution time with statistical analysis

set -e

# Configuration
ITERATIONS=${1:-100}
WARMUP=${2:-10}
OUTPUT_FILE="/tmp/perf_results.txt"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo "=========================================="
echo "   ZAM Runtime Performance Benchmark"
echo "=========================================="
echo "Iterations: $ITERATIONS"
echo "Warmup: $WARMUP"
echo ""

# Test files
TEST_FILES=(
    "test-suite/fixtures/factorial.byt"
    "data/factorial.ml.byt"
    "test-suite/fixtures/example1.byt"
)

# Build tools first
echo "Building tools..."
cabal build -v0 2>/dev/null || true

# Function to measure Haskell runtime
measure_haskell() {
    local file=$1
    local times=()
    
    for i in $(seq 1 $ITERATIONS); do
        # Use time command and capture real time
        local start=$(date +%s%N)
        cabal exec -v0 -- runhaskell test-runtime/TestFile.hs "$file" >/dev/null 2>&1
        local end=$(date +%s%N)
        
        # Calculate elapsed time in milliseconds
        local elapsed=$(( (end - start) / 1000000 ))
        times+=($elapsed)
    done
    
    printf "%s\n" "${times[@]}"
}

# Function to measure C runtime
measure_c() {
    local file=$1
    local times=()
    local success=0
    local fail=0
    
    for i in $(seq 1 $ITERATIONS); do
        local start=$(date +%s%N)
        if ./runtime/camlrun "$file" >/dev/null 2>&1; then
            local end=$(date +%s%N)
            local elapsed=$(( (end - start) / 1000000 ))
            times+=($elapsed)
            ((success++))
        else
            ((fail++))
        fi
    done
    
    echo "SUCCESS:$success FAIL:$fail"
    printf "%s\n" "${times[@]}"
}

# Function to calculate statistics
calculate_stats() {
    local times=($@)
    local n=${#times[@]}
    
    if [ $n -eq 0 ]; then
        echo "N/A N/A N/A N/A"
        return
    fi
    
    # Calculate mean
    local sum=0
    for t in "${times[@]}"; do
        sum=$((sum + t))
    done
    local mean=$((sum / n))
    
    # Calculate min and max
    local min=${times[0]}
    local max=${times[0]}
    for t in "${times[@]}"; do
        [ $t -lt $min ] && min=$t
        [ $t -gt $max ] && max=$t
    done
    
    # Calculate std dev (approximate)
    local sumsq=0
    for t in "${times[@]}"; do
        local diff=$((t - mean))
        sumsq=$((sumsq + diff * diff))
    done
    local variance=$((sumsq / n))
    local stddev=$(echo "scale=2; sqrt($variance)" | bc 2>/dev/null || echo "N/A")
    
    echo "$mean $min $max $stddev"
}

# Main benchmark loop
for testfile in "${TEST_FILES[@]}"; do
    if [ ! -f "$testfile" ]; then
        echo -e "${YELLOW}Skipping $testfile (not found)${NC}"
        continue
    fi
    
    echo "=========================================="
    echo "Test: $testfile"
    echo "=========================================="
    
    # Warmup runs
    echo -n "Warming up..."
    for i in $(seq 1 $WARMUP); do
        cabal exec -v0 -- runhaskell test-runtime/TestFile.hs "$testfile" >/dev/null 2>&1 || true
        ./runtime/camlrun "$testfile" >/dev/null 2>&1 || true
    done
    echo " done"
    
    # Measure Haskell
    echo -n "Measuring Haskell runtime ($ITERATIONS runs)..."
    haskell_times=()
    for i in $(seq 1 $ITERATIONS); do
        start=$(date +%s%N)
        cabal exec -v0 -- runhaskell test-runtime/TestFile.hs "$testfile" >/dev/null 2>&1
        end=$(date +%s%N)
        elapsed=$(( (end - start) / 1000000 ))
        haskell_times+=($elapsed)
        [ $((i % 20)) -eq 0 ] && echo -n "."
    done
    echo " done"
    
    # Measure C
    echo -n "Measuring C runtime ($ITERATIONS runs)..."
    c_times=()
    c_success=0
    c_fail=0
    for i in $(seq 1 $ITERATIONS); do
        start=$(date +%s%N)
        if ./runtime/camlrun "$testfile" >/dev/null 2>&1; then
            end=$(date +%s%N)
            elapsed=$(( (end - start) / 1000000 ))
            c_times+=($elapsed)
            ((c_success++))
        else
            ((c_fail++))
        fi
        [ $((i % 20)) -eq 0 ] && echo -n "."
    done
    echo " done"
    
    # Calculate statistics
    read h_mean h_min h_max h_stddev <<< $(calculate_stats "${haskell_times[@]}")
    read c_mean c_min c_max c_stddev <<< $(calculate_stats "${c_times[@]}")
    
    # Display results
    echo ""
    echo "Results (milliseconds):"
    echo "------------------------------------------"
    printf "%-20s %10s %10s\n" "Metric" "Haskell" "C Runtime"
    echo "------------------------------------------"
    printf "%-20s %10s %10s\n" "Mean" "${h_mean}ms" "${c_mean}ms"
    printf "%-20s %10s %10s\n" "Min" "${h_min}ms" "${c_min}ms"
    printf "%-20s %10s %10s\n" "Max" "${h_max}ms" "${c_max}ms"
    printf "%-20s %10s %10s\n" "Std Dev" "${h_stddev}ms" "${c_stddev}ms"
    printf "%-20s %10s %10s\n" "Success Rate" "100%" "${c_success}/${ITERATIONS}"
    echo "------------------------------------------"
    
    # Calculate speedup
    if [ "$c_mean" != "N/A" ] && [ $c_mean -gt 0 ]; then
        speedup=$(echo "scale=2; $h_mean / $c_mean" | bc 2>/dev/null || echo "N/A")
        echo "Speedup (Haskell/C): ${speedup}x"
    fi
    
    echo ""
done

echo "=========================================="
echo "Benchmark Complete"
echo "=========================================="
