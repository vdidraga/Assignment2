#!/usr/bin/env bash
# Runs the Part 2 FCT experiment against a Mininet network that is already up.
#
# Usage (in a second terminal, while `make` is running in the first one):
#   sudo ./run_fct.sh                 # 5 runs, 10-packet flows, 5 Mbit/s UDP
#   sudo RUNS=10 SIZE=20 RATE=2M ./run_fct.sh
#
# What it does:
#   1. starts the fctm receiver on h5 and an iperf UDP server on h6
#   2. baseline:  RUNS short flows h1 -> h5 with no other traffic
#   3. congested: starts a long UDP flow h2 -> h6, waits for the queue to fill,
#      then runs RUNS short flows h1 -> h5 again
#   4. prints every FCT plus the average of each phase, and saves them to
#      fct_results.csv in the current folder

set -u

RUNS=${RUNS:-5}        # short flows per phase
SIZE=${SIZE:-10}       # short-flow size in packets
RATE=${RATE:-5M}       # long UDP flow rate
WARMUP=${WARMUP:-3}    # seconds to let the long flow fill the queue

H5_IP=10.0.5.5
H6_IP=10.0.6.6

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
if [ "$(uname -m)" = "aarch64" ] || [ "$(uname -m)" = "arm64" ]; then
    FCTM="$SCRIPT_DIR/fctm_arm"
else
    FCTM="$SCRIPT_DIR/fctm"
fi
OUT=fct_results.csv
LOGDIR=$(mktemp -d /tmp/fct.XXXX)

die() { echo "error: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run with sudo"
[ -x "$FCTM" ] || chmod +x "$FCTM" 2>/dev/null || die "cannot run $FCTM"
command -v mnexec >/dev/null || die "mnexec not found (is Mininet installed?)"

# Run a command inside a Mininet host's network namespace.
# Mininet starts each host as `bash ... -is mininet:<name>`; we join that process.
on() {
    local host=$1; shift
    local pid
    pid=$(pgrep -f "mininet:${host}\$" | head -n1)
    [ -n "$pid" ] || die "host $host not found - is the network running (make)?"
    # exec, so a backgrounded call's $! is the real process and can be killed
    exec mnexec -a "$pid" "$@"
}

BG_PIDS=()
cleanup() {
    for p in "${BG_PIDS[@]}"; do kill "$p" 2>/dev/null; done
    # belt and braces: make sure nothing this script started keeps running
    pkill -f "iperf -c $H6_IP" 2>/dev/null
    pkill -f "iperf -s -u" 2>/dev/null
    pkill -f "fctm -s" 2>/dev/null
    wait 2>/dev/null
    rm -rf "$LOGDIR"
}
trap cleanup EXIT INT TERM

# One short flow; prints the FCT in seconds (empty if fctm failed).
one_fct() {
    on h1 timeout 30 "$FCTM" -c "$SIZE" -i "$H5_IP" 2>&1 | sed -n 's/^FCT: \([0-9.]*\)s$/\1/p'
}

# Runs RUNS short flows, records them under the given label.
phase() {
    local label=$1 i fct sum=0 n=0
    echo "== $label =="
    for i in $(seq 1 "$RUNS"); do
        fct=$(one_fct)
        if [ -z "$fct" ]; then
            echo "  run $i: failed (no FCT printed)"
        else
            echo "  run $i: ${fct} s"
            echo "$label,$i,$fct" >> "$OUT"
            sum=$(echo "$sum + $fct" | bc -l); n=$((n + 1))
        fi
        sleep 1
    done
    if [ "$n" -gt 0 ]; then
        printf "  average: %.6f s over %d runs\n\n" "$(echo "$sum / $n" | bc -l)" "$n"
    fi
}

echo "size=$SIZE packets, runs=$RUNS, long flow=$RATE UDP"
echo "phase,run,fct_s" > "$OUT"

# Receivers
on h5 "$FCTM" -s 600 -i "$H5_IP" > "$LOGDIR/fctm_server.log" 2>&1 &
BG_PIDS+=($!)
on h6 iperf -s -u -i 1 > "$LOGDIR/iperf_server.log" 2>&1 &
BG_PIDS+=($!)
sleep 1

phase baseline

# Long flow: runs long enough to cover every congested run, killed at the end.
on h2 iperf -c "$H6_IP" -u -t 600 -b "$RATE" > "$LOGDIR/iperf_client.log" 2>&1 &
IPERF_PID=$!
BG_PIDS+=($IPERF_PID)
sleep "$WARMUP"

phase congested

kill "$IPERF_PID" 2>/dev/null
echo "results saved to $OUT"