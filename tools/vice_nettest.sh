#!/bin/sh
#
# Run the nettest client in VICE (x64sc) with an emulated WiC64 against a
# local nettestd.
#
#   tools/vice_nettest.sh [program.prg] [nettestd options...]
#
# Starts tools/nettestd.py and x64sc with the WiC64 on the user port, the
# program put straight into memory and run, waits for the client to report
# DONE, closes VICE, prints the results and exits with 0 (all passed),
# 1 (failures) or 2 (no report in time).
#
# Environment: VICE_X64SC (the x64sc to run, default x64sc in the PATH),
# TIMEOUT (seconds, default 400), LOG (server log file), VICE_LOG (VICE's
# output, with the WiC64 trace), PORT (default 6464), WIC64_TRACE (VICE's
# -wic64tracelevel, default 1: one line per command), VICE_ARGS (more
# x64sc options, e.g. -warp).
#
# VICE 3.10 loses TCP data and leaves failed writes unanswered; a VICE
# with the fixes is described in docs/drivers.md (WiC64).
#
PRG=${1:-build/nettestc64wic.prg}
[ $# -gt 0 ] && shift
LOG=${LOG:-build/nettest.log}
VICE_LOG=${VICE_LOG:-build/vice.log}
TIMEOUT=${TIMEOUT:-400}
PORT=${PORT:-6464}
X64SC=${VICE_X64SC:-x64sc}
HERE=$(dirname "$0")

python3 "$HERE/nettestd.py" --port "$PORT" --exit-on-done --timeout "$TIMEOUT" "$@" > "$LOG" 2>&1 &
SRV=$!
sleep 1
if ! kill -0 $SRV 2>/dev/null; then
    echo "nettestd did not start:"
    cat "$LOG"
    exit 2
fi
echo "server log: $LOG, VICE log: $VICE_LOG"
"$X64SC" -default -userportdevice 23 -wic64trace -wic64tracelevel "${WIC64_TRACE:-1}" \
    -sounddev dummy -autostartprgmode 1 $VICE_ARGS -autostart "$PRG" > "$VICE_LOG" 2>&1 &
VICE=$!
trap 'kill $SRV $VICE 2>/dev/null' INT TERM EXIT

rc=0
wait $SRV || rc=$?
kill $VICE 2>/dev/null
sed -n '/=====/,/=====/p' "$LOG"
[ $rc -eq 2 ] && echo "no DONE from the C64 within ${TIMEOUT}s (see $VICE_LOG)"
exit $rc
