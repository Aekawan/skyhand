#!/bin/zsh
# Pairing through iCloud, end to end on one Mac, with a folder standing in for iCloud Keychain and the
# "allow this device?" question answered by a flag. No permissions needed (test pattern).
#   publish → pair + allow → reconnect → removed on the device → pair again → not allowed → QR-style code still works
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release >/dev/null
B=.build/release
PORT=${PORT:-7496}
STATE=build/selftest-icloud
LOG=build/selftest-icloud-host.log
rm -rf $STATE; mkdir -p $STATE/host $STATE/cloud $STATE/phone $STATE/phone2 $STATE/qr
AGENTS=()
: > $LOG
CODE=$(head -c 16 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=')
HOST_PID=
trap '[[ -n $HOST_PID ]] && kill $HOST_PID 2>/dev/null || true' EXIT
start_host() {
  $B/SkyhandHost --test-pattern --port $PORT --allow-sleep --relay off --state-dir $STATE/host \
    --icloud-dir $STATE/cloud --icloud-approve $1 --pairing-code $CODE $AGENTS 2>>$LOG &
  HOST_PID=$!
  sleep 1.5
}
stop_host() { kill $HOST_PID; wait $HOST_PID 2>/dev/null || true; HOST_PID= }
viewer() { $B/SkyhandViewer --port $PORT --icloud-dir $STATE/cloud --seconds 4 "$@" }
fail() { echo "FAIL: $1"; exit 1 }

start_host allow
echo "== The Mac publishes its entry"
ls $STATE/cloud | grep -q '^mac\.' || fail "no entry published"
echo "== A device on the same account pairs, and is allowed on the Mac"
viewer --state-dir $STATE/phone >/dev/null || fail "pairing through iCloud"
grep -q "asks to pair through iCloud" $LOG || fail "the Mac did not ask"
sleep 0.5
viewer --state-dir $STATE/phone --icloud listed || fail "device not listed in the entry"
echo "== Reconnect as a paired device (no question)"
ASKED=$(grep -c "asks to pair through iCloud" $LOG)
viewer --state-dir $STATE/phone >/dev/null || fail "paired reconnect"
[[ $(grep -c "asks to pair through iCloud" $LOG) == $ASKED ]] || fail "asked again for a paired device"
echo "== Removed on the device: the Mac unpairs it and clears the note, what it started ends, and the code is a new one"
CLOUD_CODE=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["code"])' $STATE/host/icloud-pairing.json)
viewer --state-dir $STATE/phone --icloud leave
sleep 4
ls $STATE/cloud | grep -q '^left\.' && fail "note not cleared"
viewer --state-dir $STATE/phone --icloud listed >/dev/null && fail "still listed after leaving"
grep -q "this Mac was removed on that device (told through iCloud)" $LOG || fail "the Mac did not unpair"
[[ $(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["code"])' $STATE/host/icloud-pairing.json) != $CLOUD_CODE ]] || fail "still the old code"
echo "== Pair again: the Mac asks again"
viewer --state-dir $STATE/phone >/dev/null || fail "pairing again"
[[ $(grep -c "asks to pair through iCloud" $LOG) == $((ASKED + 1)) ]] || fail "did not ask when pairing again"
stop_host

echo "== Not allowed on the Mac: refused, and not asked again straight away"
start_host deny
viewer --state-dir $STATE/phone2 >/dev/null 2>&1 && fail "a refused device got a stream"
viewer --state-dir $STATE/phone2 >/dev/null 2>&1 && fail "a refused device got a stream the second time"
[[ $(grep -c 'rejecting client: not allowed on the Mac' $LOG) == 2 ]] || fail "expected two refusals"
[[ $(grep -c -- "--icloud-approve: not allowing" $LOG) == 1 ]] || fail "asked twice within 10 minutes"
viewer --state-dir $STATE/phone2 --icloud listed >/dev/null && fail "a refused device is listed"
echo "== A one-time style pairing code still works next to it"
$B/SkyhandViewer --port $PORT --state-dir $STATE/qr --seconds 2 --pairing-code $CODE >/dev/null || fail "code pairing"
$B/SkyhandViewer --port $PORT --state-dir $STATE/qr --seconds 2 >/dev/null || fail "paired reconnect after code pairing"
stop_host

echo "== Turned off: the entry leaves iCloud and its code stops working"
python3 - $STATE/host/icloud-pairing.json <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["enabled"] = False; json.dump(d, open(p, "w"))
PY
cp -R $STATE/cloud $STATE/cloud-before
start_host allow
ls $STATE/cloud | grep -q '^mac\.' && fail "entry still there after turning off"
$B/SkyhandViewer --port $PORT --icloud-dir $STATE/cloud-before --state-dir $STATE/phone2 --seconds 2 >/dev/null 2>&1 \
  && fail "the old code still pairs"
stop_host
echo "OK — pairing through iCloud"
