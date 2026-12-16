#!/bin/bash
#
# Run nettest on a Picocomputer 6502 (RP6502) with Wi-Fi, against a local
# tools/nettestd.py.  The ROM goes over the machine's telnet console with
# the SDK's rp6502.py (upload, then LOAD); the console must be on (in the
# monitor: SET PORT 23, SET KEY ...).
#
# usage: tools/rp6502_nettest.sh build/nettestrp.rp6502 [nettestd options]
#
#   RP6502_HOST  the machine's address (required)
#   RP6502_KEY   the telnet console's passkey
#   RP6502_PY    the SDK's rp6502.py (rp6502.py in PATH)
#   LOG          nettestd's log (build/nettest.log); TIMEOUT seconds (400)
#
ROM=${1:-build/nettestrp.rp6502}
[ $# -gt 0 ] && shift
LOG=${LOG:-build/nettest.log}
TIMEOUT=${TIMEOUT:-400}
PORT=${PORT:-6464}
RP6502_PY=${RP6502_PY:-$(command -v rp6502.py)}
HERE=$(dirname "$0")

if [ -z "$RP6502_HOST" ]; then
    echo "set RP6502_HOST to the machine's address"
    exit 2
fi
if [ -z "$RP6502_PY" ] || [ ! -f "$RP6502_PY" ]; then
    echo "no rp6502.py: set RP6502_PY to the SDK's tools/rp6502.py"
    exit 2
fi

python3 "$HERE/nettestd.py" --port "$PORT" --exit-on-done --timeout "$TIMEOUT" "$@" > "$LOG" 2>&1 &
SRV=$!
sleep 1
if ! kill -0 $SRV 2>/dev/null; then
    echo "nettestd did not start (another one on port $PORT?):"
    cat "$LOG"
    exit 2
fi
trap 'kill $SRV 2>/dev/null' INT TERM EXIT
echo "server log: $LOG"
# rp6502.py waits for the monitor's prompt after LOAD, which does not come
# while the program runs: it says "console did not respond" then.  What
# counts is that the ROM was loaded.
OUT=$(python3 "$RP6502_PY" run -d "$RP6502_HOST" ${RP6502_KEY:+-k "$RP6502_KEY"} -t false "$ROM" 2>&1)
if ! grep -q "Loading ROM" <<< "$OUT"; then
    echo "$OUT"
    echo "rp6502.py could not load the ROM: is the telnet console on?"
    exit 2
fi

rc=0
wait $SRV || rc=$?
sed -n '/=====/,/=====/p' "$LOG"
[ $rc -eq 2 ] && echo "no DONE from the RP6502 within ${TIMEOUT}s"
exit $rc
