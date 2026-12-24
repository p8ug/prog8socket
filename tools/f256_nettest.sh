#!/bin/bash
#
# Run nettest on a Foenix/Wildbits F256 (the F256K2's WizFi360 by default),
# against a local tools/nettestd.py.  The program goes in over the
# machine's USB debug port with FoenixMgr (foenixmgr run-pgz), which needs
# cpu=65c02 in its foenixmgr.ini to start it (docs/drivers.md).
#
# usage: tools/f256_nettest.sh build/nettestf256.pgz [nettestd options]
#
#   FOENIXMGR    the directory of foenixmgr.ini (else the current one or
#                the home directory, as foenixmgr looks)
#   F256_MGR     the FoenixMgr command (foenixmgr)
#   LOG          nettestd's log (build/nettest.log); TIMEOUT seconds (400)
#
PGZ=${1:-build/nettestf256.pgz}
[ $# -gt 0 ] && shift
LOG=${LOG:-build/nettest.log}
TIMEOUT=${TIMEOUT:-400}
PORT=${PORT:-6464}
F256_MGR=${F256_MGR:-foenixmgr}
HERE=$(dirname "$0")
PGZ=$(cd "$(dirname "$PGZ")" && pwd)/$(basename "$PGZ")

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
if ! (cd "${FOENIXMGR:-.}" && $F256_MGR run-pgz "$PGZ"); then
    echo "$F256_MGR could not load the program"
    exit 2
fi

rc=0
wait $SRV || rc=$?
sed -n '/=====/,/=====/p' "$LOG"
[ $rc -eq 2 ] && echo "no DONE from the F256 within ${TIMEOUT}s"
exit $rc
