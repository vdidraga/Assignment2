#!/usr/bin/env bash
# Runs the Part 4 load-balancer experiment against a Mininet network that is already up.
#
# Usage (in a second terminal, from PartX/P4Template, while `make` runs in the first):
#   sudo ../../tools/run_lb.sh                  # 1000 packets to the VIP
#   sudo COUNT=400 ../../tools/run_lb.sh
#
# Starts server.py on h5-h8, sends COUNT packets from h1 to the VIP with client.py,
# then prints how many packets each receiver counted and saves them to lb_results.csv.

set -u

COUNT=${COUNT:-1000}          # packets sent by the client
INTERVAL=${INTERVAL:-0.01}    # seconds between packets
VIP=${VIP:-10.0.10.10}
PORT=${PORT:-5000}
SCRIPTS=${SCRIPTS:-$(pwd)/../scripts}

CLIENT_IP=10.0.1.1
RECEIVERS="h5:10.0.5.5 h6:10.0.6.6 h7:10.0.7.7 h8:10.0.8.8"
OUT=lb_results.csv
LOGDIR=$(mktemp -d /tmp/lb.XXXX)

die() { echo "error: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run with sudo"
[ -f "$SCRIPTS/server.py" ] && [ -f "$SCRIPTS/client.py" ] \
    || die "server.py/client.py not found in $SCRIPTS (run from PartX/P4Template or set SCRIPTS=...)"
command -v mnexec >/dev/null || die "mnexec not found (is Mininet installed?)"

# Run a command inside a Mininet host. Always called in a subshell (background or
# pipeline), so exec makes $! the real process.
on() {
    local host=$1; shift
    local pid
    pid=$(pgrep -f "mininet:${host}\$" | head -n1)
    [ -n "$pid" ] || die "host $host not found - is the network running (make)?"
    exec mnexec -a "$pid" "$@"
}

BG_PIDS=()
cleanup() {
    for p in "${BG_PIDS[@]}"; do kill "$p" 2>/dev/null; done
    pkill -f "$SCRIPTS/server.py" 2>/dev/null
    wait 2>/dev/null
    rm -rf "$LOGDIR"
}
trap cleanup EXIT INT TERM

for r in $RECEIVERS; do
    h=${r%%:*}; ip=${r#*:}
    pgrep -f "mininet:${h}\$" >/dev/null || die "host $h not found - is the network running (make)?"
    # -u: unbuffered output, so the log can be read while the server runs
    on "$h" python3 -u "$SCRIPTS/server.py" --bind-ip "$ip" --port "$PORT" \
        --client-ip "$CLIENT_IP" --interval 1 > "$LOGDIR/$h.log" 2>&1 &
    BG_PIDS+=($!)
done
sleep 2

echo "sending $COUNT packets from h1 to $VIP:$PORT ..."
on h1 python3 "$SCRIPTS/client.py" --server-ip "$VIP" --server-port "$PORT" \
    --count "$COUNT" --interval "$INTERVAL" > "$LOGDIR/client.log" 2>&1 &
wait $!
SENT=$(sed -n 's/.*Sent \([0-9]*\)\/.*/\1/p' "$LOGDIR/client.log" | tail -n1)
SENT=${SENT:-0}

# servers report every second; wait for the last packets and the next report
sleep 3

echo
printf "%-10s %-12s %s\n" receiver ip packets
echo "receiver,ip,packets" > "$OUT"
TOTAL=0
for r in $RECEIVERS; do
    h=${r%%:*}; ip=${r#*:}
    n=$(sed -n 's/.*total: \([0-9]*\).*/\1/p' "$LOGDIR/$h.log" | tail -n1)
    n=${n:-0}
    printf "%-10s %-12s %s\n" "$h" "$ip" "$n"
    echo "$h,$ip,$n" >> "$OUT"
    TOTAL=$((TOTAL + n))
done
echo "sent,$CLIENT_IP,$SENT" >> "$OUT"
echo
echo "sent: $SENT   received: $TOTAL"
echo "results saved to $OUT"