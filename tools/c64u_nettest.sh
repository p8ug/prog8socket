#!/bin/sh
#
# Run the nettest client on a C64 Ultimate against a local nettestd.
#
#   tools/c64u_nettest.sh [program.prg]
#
# Starts tools/nettestd.py, uploads and runs the program with the c64u tool,
# waits for the client to report DONE, prints the results and exits with
# 0 (all passed), 1 (failures) or 2 (no report in time).
#
# Environment: TIMEOUT (seconds, default 300), LOG (server log file),
# C64U_DEVICE (c64u device name), PORT (default 6464).
#
PRG=${1:-build/nettestc64.prg}
LOG=${LOG:-build/nettest.log}
TIMEOUT=${TIMEOUT:-300}
PORT=${PORT:-6464}
HERE=$(dirname "$0")

python3 "$HERE/nettestd.py" --port "$PORT" --exit-on-done --timeout "$TIMEOUT" > "$LOG" 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null' INT TERM

sleep 1
if ! kill -0 $SRV 2>/dev/null; then
    echo "nettestd did not start:"
    cat "$LOG"
    exit 2
fi
echo "server log: $LOG"
if ! c64u runners run-prg-upload "$PRG"; then
    kill $SRV 2>/dev/null
    exit 2
fi

rc=0
wait $SRV || rc=$?
sed -n '/=====/,/=====/p' "$LOG"
if [ $rc -eq 2 ]; then
    echo "no DONE from the C64 within ${TIMEOUT}s; its screen:"
    python3 "$HERE/c64screen.py" || true
fi
exit $rc
