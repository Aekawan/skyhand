#!/bin/zsh
# End-to-end check on one Mac without any permissions:
# pairing + authenticated handshake → synthetic test pattern → hardware encode → UDP (FEC) / TCP → hardware decode.
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release >/dev/null
B=.build/release
PORT=${PORT:-7497}
OUT=${OUT:-build/selftest.h265}
STATE=build/selftest-state
rm -rf $STATE; mkdir -p $STATE/host $STATE/viewer $STATE/stranger
# A fixed code for this run only (real pairing uses a one-time code from the menu bar QR).
CODE=$(head -c 16 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=')
HOST_PID=
trap '[[ -n $HOST_PID ]] && kill $HOST_PID 2>/dev/null || true' EXIT
start_host() {
  $B/SkyhandHost --test-pattern --port $PORT --codec $1 --allow-sleep \
    --state-dir $STATE/host --pairing-code $CODE 2>>build/selftest-host.log &
  HOST_PID=$!
  sleep 1
}
stop_host() { kill $HOST_PID; wait $HOST_PID 2>/dev/null || true; HOST_PID= }
step() {
  local label=$1 codec=$2; shift 2
  start_host $codec
  echo "== $label"
  $B/SkyhandViewer --port $PORT --state-dir $STATE/viewer --seconds 3 "$@"
  stop_host
}
: > build/selftest-host.log
step "Pair + UDP + HEVC"           hevc --pairing-code $CODE --dump $OUT
step "Paired reconnect, 5% loss"   hevc --simulate-loss 0.05
step "UDP + H.264"                 h264
step "TCP fallback + HEVC"         hevc --transport tcp
echo "== Unpaired device must be refused"
start_host hevc
cp $STATE/viewer/known-hosts.json $STATE/stranger/   # it knows the host key but was never paired
if $B/SkyhandViewer --port $PORT --state-dir $STATE/stranger --seconds 2 >/dev/null 2>&1; then
  echo "FAIL: unpaired device got a stream"; exit 1
fi
grep -q "not paired" build/selftest-host.log && echo "refused: not paired"
stop_host
echo "OK — HEVC stream saved to $OUT (play: ffplay -f hevc $OUT)"
