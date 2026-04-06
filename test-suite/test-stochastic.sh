#!/bin/bash
# Stochastic Test System - Measure test reliability across multiple runs

set -e

# Defaults
RUNS=100
TEST_FILE=""
RUNTIME="both"
COMPILE=false
VERBOSE=false

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

usage() {
    echo "Usage: $0 [OPTIONS] <test_file>"
    echo ""
    echo "Options:"
    echo "  -n, --runs N       Number of runs (default: 100)"
    echo "  -r, --runtime {haskell|c|both}  Which runtime to test (default: both)"
    echo "  -c, --compile      Recompile .ml file before each run"
    echo "  -v, --verbose      Show detailed output"
    echo "  -h, --help         Show this help"
    echo ""
    echo "Examples:"
    echo "  $0 test-suite/fixtures/factorial.byt                    # Test bytecode 100 times"
    echo "  $0 -n 50 -r c data/factorial.ml    # Test C runtime only, 50 runs"
    echo "  $0 -c -n 30 data/factorial.ml      # Recompile and test 30 times"
}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -n|--runs)
            RUNS="$2"
            shift 2
            ;;
        -r|--runtime)
            RUNTIME="$2"
            shift 2
            ;;
        -c|--compile)
            COMPILE=true
            shift
            ;;
        -v|--verbose)
            VERBOSE=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Unknown option: $1"
            usage
            exit 1
            ;;
        *)
            TEST_FILE="$1"
            shift
            ;;
    esac
done

if [[ -z "$TEST_FILE" ]]; then
    echo "Error: No test file specified"
    usage
    exit 1
fi

# Determine bytecode path
if [[ "$TEST_FILE" == *.ml ]]; then
    ML_FILE="$TEST_FILE"
    BYT_FILE="${TEST_FILE}.byt"
else
    BYT_FILE="$TEST_FILE"
    ML_FILE=""
fi

# Verify files exist
if [[ "$COMPILE" == false ]] && [[ ! -f "$BYT_FILE" ]]; then
    echo "Error: Bytecode file not found: $BYT_FILE"
    exit 1
fi

if [[ "$COMPILE" == true ]] && [[ -z "$ML_FILE" ]]; then
    echo "Error: --compile requires an .ml file"
    exit 1
fi

# Build Haskell tools
echo "Building tools..."
cabal build runtime-model -v0 2>/dev/null

# Initialize counters
declare -A HASKELL_RESULTS
declare -A C_RESULTS
HASKELL_SUCCESSES=0
C_SUCCESSES=0
HASKELL_TIMES=()
C_TIMES=()

# Run Haskell model
run_haskell() {
    local start_time=$(date +%s%N)
    if cabal exec -- runhaskell test-runtime/TestFile.hs "$BYT_FILE" >/dev/null 2>&1; then
        local end_time=$(date +%s%N)
        local elapsed=$(( (end_time - start_time) / 1000000 ))  # ms
        HASKELL_TIMES+=("$elapsed")
        return 0
    else
        return 1
    fi
}

# Run C runtime  
run_c() {
    local start_time=$(date +%s%N)
    if ./runtime/camlrun "$BYT_FILE" >/dev/null 2>&1; then
        local end_time=$(date +%s%N)
        local elapsed=$(( (end_time - start_time) / 1000000 ))  # ms
        C_TIMES+=("$elapsed")
        return 0
    else
        local exit_code=$?
        return $exit_code
    fi
}

# Calculate mean
calc_mean() {
    local arr=($@)
    local sum=0
    local count=${#arr[@]}
    if [[ $count -eq 0 ]]; then
        echo "N/A"
        return
    fi
    for t in "${arr[@]}"; do
        sum=$((sum + t))
    done
    echo "scale=3; $sum / $count / 1000" | bc -l 2>/dev/null || echo "N/A"
}

# Print report
print_report() {
    echo ""
    echo "================================================================"
    echo "           STOCHASTIC TEST REPORT"
    echo "================================================================"
    echo "Test file: $TEST_FILE"
    echo "Runs: $RUNS"
    if [[ "$COMPILE" == true ]]; then
        echo "Mode: Recompile before each run"
    fi
    echo ""
    
    if [[ "$RUNTIME" == "haskell" ]] || [[ "$RUNTIME" == "both" ]]; then
        echo "Haskell Runtime Model:"
        echo "  Success: $HASKELL_SUCCESSES/$RUNS ($(echo "scale=1; $HASKELL_SUCCESSES * 100 / $RUNS" | bc -l 2>/dev/null || echo "N/A")%)"
        echo "  Mean time: $(calc_mean "${HASKELL_TIMES[@]}")s"
        echo ""
    fi
    
    if [[ "$RUNTIME" == "c" ]] || [[ "$RUNTIME" == "both" ]]; then
        C_FAILURES=$((RUNS - C_SUCCESSES))
        echo "C Runtime (camlrun):"
        echo "  Success: $C_SUCCESSES/$RUNS ($(echo "scale=1; $C_SUCCESSES * 100 / $RUNS" | bc -l 2>/dev/null || echo "N/A")%)"
        echo "  Failures: $C_FAILURES/$RUNS ($(echo "scale=1; $C_FAILURES * 100 / $RUNS" | bc -l 2>/dev/null || echo "N/A")%)"
        echo "  Mean time: $(calc_mean "${C_TIMES[@]}")s"
        echo ""
    fi
    
    if [[ "$RUNTIME" == "both" ]]; then
        echo "Comparison:"
        if [[ $HASKELL_SUCCESSES -eq $RUNS ]] && [[ $C_SUCCESSES -lt $RUNS ]]; then
            echo "  Haskell model is fully reliable (100%)"
            echo "  C runtime has stability issues ($(echo "scale=1; ($RUNS - $C_SUCCESSES) * 100 / $RUNS" | bc -l 2>/dev/null || echo "N/A")% failure rate)"
        elif [[ $HASKELL_SUCCESSES -gt $C_SUCCESSES ]]; then
            local ratio=$(echo "scale=2; $HASKELL_SUCCESSES / $C_SUCCESSES" | bc -l 2>/dev/null || echo "N/A")
            echo "  Haskell is ${ratio}x more reliable than C runtime"
        fi
        echo ""
    fi
    
    echo "================================================================"
}

# Main test loop
echo ""
echo "Starting stochastic test..."
echo "Runs: $RUNS"
echo "Test: $TEST_FILE"
echo ""

for i in $(seq 1 $RUNS); do
    # Progress bar
    if [[ $((i % 10)) -eq 0 ]] || [[ $i -eq 1 ]] || [[ $i -eq $RUNS ]]; then
        printf "\rProgress: %d/%d (%.0f%%)" $i $RUNS $(echo "scale=1; $i * 100 / $RUNS" | bc -l 2>/dev/null || echo "0")
    fi
    
    # Compile if needed
    if [[ "$COMPILE" == true ]]; then
        cabal run zam -- "$ML_FILE" >/dev/null 2>&1 || true
    fi
    
    # Run Haskell model
    if [[ "$RUNTIME" == "haskell" ]] || [[ "$RUNTIME" == "both" ]]; then
        if run_haskell; then
            HASKELL_SUCCESSES=$((HASKELL_SUCCESSES + 1))
        fi
    fi
    
    # Run C runtime
    if [[ "$RUNTIME" == "c" ]] || [[ "$RUNTIME" == "both" ]]; then
        if run_c; then
            C_SUCCESSES=$((C_SUCCESSES + 1))
        fi
    fi
done

printf "\n"
print_report
