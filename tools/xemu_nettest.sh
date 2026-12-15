#!/bin/bash
#
# Run nettest (or soak) for the MEGA65 in Xemu, with the emulated Ethernet
# on a TAP device, against tools/nettestd.py.  Xemu's Ethernet needs Linux
# (/dev/net/tun) and a TAP device made beforehand, owned by the user:
#     sudo ip tuntap add dev tap0 mode tap user $USER
#     sudo ip link set tap0 up      (and into a bridge, or an address of its own)
#
# usage: tools/xemu_nettest.sh build/nettestm65.prg [nettestd options]
#
#   XMEGA65     the Xemu binary (xmega65)
#   XEMU_TAP    the TAP device (tap0)
#   XEMU_HOST   run it all on that host over ssh (Xemu and nettestd), with
#               the files in XEMU_DIR there (libnet_m65); the program must
#               then be built with SERVER=that host's address
#   ETH_BIN     mega-ip's ETHML.BIN (build/ETHML.BIN)
#   LOG         nettestd's log (build/nettest.log); TIMEOUT seconds (400)
#
# The program and ETHML.BIN go into a directory that Xemu gives the MEGA65
# as its SD card (-hdosvirt -hdosdir).  Xemu runs without a window
# (-headless) and in real time: mega-ip's timers count frames.
#
PRG=${1:-build/nettestm65.prg}
[ $# -gt 0 ] && shift
LOG=${LOG:-build/nettest.log}
TIMEOUT=${TIMEOUT:-400}
PORT=${PORT:-6464}
ETH_BIN=${ETH_BIN:-build/ETHML.BIN}
HERE=$(dirname "$0")

if [ -n "$XEMU_HOST" ]; then
    DIR=${XEMU_DIR:-libnet_m65}
    ssh "$XEMU_HOST" "mkdir -p $DIR/sd" || exit 2
    scp -q "$PRG" "$XEMU_HOST:$DIR/sd/test.prg" &&
        scp -q "$ETH_BIN" "$XEMU_HOST:$DIR/sd/ETHML.BIN" &&
        scp -q "$HERE/nettestd.py" "$HERE/xemu_nettest.sh" "$XEMU_HOST:$DIR/" || exit 2
    # the remote login shell may not be bash
    ssh "$XEMU_HOST" bash -c "'cd $DIR && XMEGA65=${XMEGA65:-xmega65} XEMU_TAP=${XEMU_TAP:-tap0} \
        LOG=nettest.log TIMEOUT=$TIMEOUT PORT=$PORT ETH_BIN=sd/ETHML.BIN \
        ./xemu_nettest.sh sd/test.prg $*'"
    rc=$?
    scp -q "$XEMU_HOST:$DIR/nettest.log" "$LOG"
    scp -q "$XEMU_HOST:$DIR/xemu.log" "$(dirname "$LOG")/xemu.log" 2>/dev/null
    exit $rc
fi

XMEGA65=${XMEGA65:-xmega65}
XEMU_TAP=${XEMU_TAP:-tap0}
XEMU_LOG=${XEMU_LOG:-$(dirname "$LOG")/xemu.log}
SD=$(dirname "$LOG")/xemu-sd
mkdir -p "$SD"
cp "$PRG" "$SD/test.prg"
[ "$(cd "$(dirname "$ETH_BIN")" && pwd)/$(basename "$ETH_BIN")" = "$(cd "$SD" && pwd)/ETHML.BIN" ] ||
    cp "$ETH_BIN" "$SD/ETHML.BIN" || exit 2

python3 "$HERE/nettestd.py" --port "$PORT" --exit-on-done --timeout "$TIMEOUT" "$@" > "$LOG" 2>&1 &
SRV=$!
sleep 1
if ! kill -0 $SRV 2>/dev/null; then
    echo "nettestd did not start:"
    cat "$LOG"
    exit 2
fi
echo "server log: $LOG, Xemu log: $XEMU_LOG"
"$XMEGA65" -headless -besure -ethertap "$XEMU_TAP" -prg "$SD/test.prg" \
    -hdosvirt -hdosdir "$SD" -dumpscreen "$(dirname "$LOG")/xemu-screen.txt" > "$XEMU_LOG" 2>&1 &
XEMU=$!
trap 'kill $SRV $XEMU 2>/dev/null' INT TERM EXIT

rc=0
wait $SRV || rc=$?
kill -TERM $XEMU 2>/dev/null
wait $XEMU 2>/dev/null
sed -n '/=====/,/=====/p' "$LOG"
[ $rc -eq 2 ] && echo "no DONE from the MEGA65 within ${TIMEOUT}s (see $XEMU_LOG)"
exit $rc
