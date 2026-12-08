#!/bin/sh
#
# Stream to a C64 Ultimate: start tools/streamd.py for one session, upload
# and run the stream client, print the server's summary.
#
#   tools/c64u_stream.sh [program.prg] [streamd options...]
#
# Exit code 0 when all frames arrived, 1 when not, 2 when the session did
# not finish in time.
#
# The video can come from stdin (streamd's --video -):
#
#   yt-dlp -o - VIDEO_ID | tools/c64u_stream.sh build/streamc64.prg --video - --audio video
#
# Environment: PORT (default 6465), TIMEOUT (seconds, default 300),
# LOG (default build/stream.log), C64U_HOST (use the Ultimate's REST API
# with curl instead of the c64u tool), C64U_DEVICE.
#
PRG=${1:-build/streamc64.prg}
[ $# -gt 0 ] && shift
LOG=${LOG:-build/stream.log}
TIMEOUT=${TIMEOUT:-300}
PORT=${PORT:-6465}
HERE=$(dirname "$0")

# <&0: a background job's stdin is /dev/null otherwise, and --video - reads it
python3 "$HERE/streamd.py" --port "$PORT" --once --timeout "$TIMEOUT" "$@" <&0 > "$LOG" 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null' INT TERM

sleep 1
if ! kill -0 $SRV 2>/dev/null; then
    echo "streamd did not start:"
    cat "$LOG"
    exit 2
fi
if [ -n "$C64U_HOST" ]; then
    upload() { curl -sSf -m 30 -X POST --data-binary @"$PRG" "http://$C64U_HOST/v1/runners:run_prg" > /dev/null; }
else
    upload() { c64u ${C64U_DEVICE:+--device "$C64U_DEVICE"} runners run-prg-upload "$PRG"; }
fi
if ! upload; then
    kill $SRV 2>/dev/null
    exit 2
fi

rc=0
wait $SRV || rc=$?
grep -E "streaming|sent|C64:|ended|timed out" "$LOG"
if [ $rc -eq 2 ]; then
    echo "no finished session within ${TIMEOUT}s; the C64 screen:"
    python3 "$HERE/c64screen.py" || true
fi
exit $rc
