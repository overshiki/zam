#!/bin/bash
# Performance measurement script
# Measures execution time with timeout handling

ITERATIONS=${1:-50}
TEST_FILE=${2:-"test-suite/fixtures/factorial.byt"}

echo "Performance Measurement: $TEST_FILE"
echo "Iterations: $ITERATIONS"
echo ""

# Measure Haskell
haskell_times=()
echo -n "Haskell runtime: "
for i in $(seq 1 $ITERATIONS); do
    start=$(date +%s%N)
    cabal exec -v0 -- runhaskell test-runtime/TestFile.hs "$TEST_FILE" >/dev/null 2>&1
    end=$(date +%s%N)
    elapsed=$(( (end - start) / 1000000 ))
    haskell_times+=($elapsed)
    [ $((i % 10)) -eq 0 ] && echo -n "."
done
echo " done"

# Measure C (with retry on failure)
c_times=()
c_success=0
echo -n "C runtime: "
for i in $(seq 1 $ITERATIONS); do
    # Try up to 3 times to get a successful run
    for attempt in 1 2 3; do
        start=$(date +%s%N)
        if timeout 2 ./runtime/camlrun "$TEST_FILE" >/dev/null 2>&1; then
            end=$(date +%s%N)
            elapsed=$(( (end - start) / 1000000 ))
            c_times+=($elapsed)
            ((c_success++))
            [ $((i % 10)) -eq 0 ] && echo -n "."
            break
        fi
    done
done
echo " done"

# Calculate statistics for Haskell
h_sum=0
h_min=${haskell_times[0]}
h_max=${haskell_times[0]}
for t in "${haskell_times[@]}"; do
    h_sum=$((h_sum + t))
    [ $t -lt $h_min ] && h_min=$t
    [ $t -gt $h_max ] && h_max=$t
done
h_mean=$((h_sum / ${#haskell_times[@]}))

# Calculate statistics for C
if [ ${#c_times[@]} -gt 0 ]; then
    c_sum=0
    c_min=${c_times[0]}
    c_max=${c_times[0]}
    for t in "${c_times[@]}"; do
        c_sum=$((c_sum + t))
        [ $t -lt $c_min ] && c_min=$t
        [ $t -gt $c_max ] && c_max=$t
    done
    c_mean=$((c_sum / ${#c_times[@]}))
else
    c_mean="N/A"
    c_min="N/A"
    c_max="N/A"
fi

echo ""
echo "Results (milliseconds):"
echo "----------------------------------------"
printf "%-15s %10s %10s\n" "Metric" "Haskell" "C"
echo "----------------------------------------"
printf "%-15s %10d %10s\n" "Runs" "${#haskell_times[@]}" "${#c_times[@]}"
printf "%-15s %10d %10s\n" "Mean" "$h_mean" "$c_mean"
printf "%-15s %10d %10s\n" "Min" "$h_min" "$c_min"
printf "%-15s %10d %10s\n" "Max" "$h_max" "$c_max"
echo "----------------------------------------"

if [ "$c_mean" != "N/A" ]; then
    speedup=$(awk "BEGIN {printf \"%.2f\", $h_mean / $c_mean}")
    echo "Speedup (C/Haskell): ${speedup}x faster"
fi

echo ""
echo "C Runtime Success Rate: $c_success/$ITERATIONS"
