#!/bin/sh
#
# Run the nettest client on a C64 Ultimate against a local nettestd.
#
#   tools/c64u_nettest.sh [program.prg] [nettestd options...]
#
# Starts tools/nettestd.py, uploads and runs the program with the c64u tool,
# waits for the client to report DONE, prints the results and exits with
# 0 (all passed), 1 (failures) or 2 (no report in time).
#
# Environment: TIMEOUT (seconds, default 300), LOG (server log file),
# C64U_DEVICE (c64u device name), PORT (default 6464), C64U_HOST (Ultimate
# host name or address: upload with curl to its REST API instead of using
# the c64u tool, which needs a GUI session on macOS).
#
# A program with overlays (p8p8: name.non beside name.prg) reads them from
# the disk it was loaded from: with C64U_HOST the script puts both on a disk
# image (c1541), mounts it on drive A (device 8) and then runs the program.
#
PRG=${1:-build/nettestc64.prg}
[ $# -gt 0 ] && shift
LOG=${LOG:-build/nettest.log}
TIMEOUT=${TIMEOUT:-300}
PORT=${PORT:-6464}
HERE=$(dirname "$0")

python3 "$HERE/nettestd.py" --port "$PORT" --exit-on-done --timeout "$TIMEOUT" "$@" > "$LOG" 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null' INT TERM

sleep 1
if ! kill -0 $SRV 2>/dev/null; then
    echo "nettestd did not start:"
    cat "$LOG"
    exit 2
fi
echo "server log: $LOG"
NON=${PRG%.prg}.non
if [ -n "$C64U_HOST" ] && [ -f "$NON" ]; then
    D64=${PRG%.prg}.d64
    name=$(basename "$PRG" .prg)
    # the program asks for the file by its source module's name, which
    # differs from the output name with -o: take it from the assembly
    want=$(python3 -c "import re,sys; m=re.search(r'p8_overlay_file\s+\.macro\s+\.byte\s+([\d,]+)', open(sys.argv[1]).read()); print(bytes(int(x) for x in m.group(1).split(',')).decode().lower())" "${PRG%.prg}.asm" 2>/dev/null)
    [ -n "$want" ] || want="$name.non"
    c1541 -format "$name,01" d64 "$D64" -write "$PRG" "$name" -write "$NON" "$want" > /dev/null 2>&1 \
        && curl -sSf -m 30 -X POST --data-binary @"$D64" "http://$C64U_HOST/v1/drives/a:mount?type=d64&mode=readonly" > /dev/null \
        || { echo "could not mount $D64 with the overlays"; kill $SRV 2>/dev/null; exit 2; }
    sleep 3                     # the drive needs a moment after the mount
    echo "overlays: $NON on drive A as $want"
fi
if [ -n "$C64U_HOST" ]; then
    upload() { curl -sSf -m 30 -X POST --data-binary @"$PRG" "http://$C64U_HOST/v1/runners:run_prg"; }
else
    upload() { c64u ${C64U_DEVICE:+--device "$C64U_DEVICE"} runners run-prg-upload "$PRG"; }
fi
if ! upload; then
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
