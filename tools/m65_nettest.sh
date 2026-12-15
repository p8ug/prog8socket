#!/bin/bash
#
# Run nettest (or soak) on a MEGA65 over Ethernet, against a local
# tools/nettestd.py.  The program goes over with etherload (mega65-tools,
# M65Connect); ETHML.BIN (mega-ip for bank 1, ML only) must be on the
# MEGA65's SD card, in capitals, next to the *.M65 files.
#
# Before each run the MEGA65 must listen: SHIFT + POUND, the power light
# blinks yellow and green (DIP switch 2 on).  Every run ends with the
# MEGA65 at READY., no longer listening.
#
# usage: tools/m65_nettest.sh build/nettestm65.prg [nettestd options]
#
#   ETHERLOAD   the etherload binary (etherload)
#   M65_IP      the MEGA65's IPv6 address and interface, as etherload -D
#               shows it (found by etherload when empty)
#   LOG         nettestd's log (build/nettest.log); TIMEOUT seconds (400)
#
PRG=${1:-build/nettestm65.prg}
[ $# -gt 0 ] && shift
LOG=${LOG:-build/nettest.log}
TIMEOUT=${TIMEOUT:-400}
PORT=${PORT:-6464}
ETHERLOAD=${ETHERLOAD:-etherload}
HERE=$(dirname "$0")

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
if ! "$ETHERLOAD" ${M65_IP:+-i "$M65_IP"} -r "$PRG"; then
    echo "etherload failed: is the MEGA65 listening (SHIFT + POUND)?"
    exit 2
fi

rc=0
wait $SRV || rc=$?
sed -n '/=====/,/=====/p' "$LOG"
[ $rc -eq 2 ] && echo "no DONE from the MEGA65 within ${TIMEOUT}s"
exit $rc
