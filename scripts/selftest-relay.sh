#!/bin/zsh
# A session through the relay, end to end on one Mac without any permissions (test pattern, relay on localhost):
#   starts on the relay and moves to a direct path by itself, within the same session
#   the direct path dies: the picture comes back through the relay, then a direct path is found again
#   the iPhone's home screen, connected without the picture (LINK_SECONDS: for how long)
#   a relay of somebody's own: from the Mac's settings, over TLS with the relay's own key
# Ports: PORT (the host), RELAY_PORT, RELAY_PORT + 5.
# RELAY_ARGS: more flags for the relay; LEFT: what it then has to answer when asked for the time left today.
set -euo pipefail
cd "${0:A:h}/.."
PORT=${PORT:-7493}
RELAY_PORT=${RELAY_PORT:-7492}
LEFT=${LEFT:-no limit}
for p in $PORT $RELAY_PORT $((RELAY_PORT + 5)); do
  if nc -z 127.0.0.1 $p 2>/dev/null; then echo "port $p is in use: set PORT and RELAY_PORT to free ports"; exit 1; fi
done
swift build -c release >/dev/null
B=.build/release
S=build/selftest-relay
rm -rf $S; mkdir -p $S/host $S/viewer
(cd relay && go build -o ../$S/skyhand-relay .)
CODE=$(head -c 16 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=')
PIDS=()
trap 'for p in $PIDS; do kill $p 2>/dev/null || true; done' EXIT
$S/skyhand-relay -listen 127.0.0.1:$RELAY_PORT ${=RELAY_ARGS:-} 2>$S/relay.log & PIDS+=$!
$B/SkyhandHost --test-pattern --port $PORT --allow-sleep --state-dir $S/host --pairing-code $CODE \
  --relay 127.0.0.1:$RELAY_PORT 2>$S/host.log & PIDS+=$!
sleep 2
need() { grep -q "$2" "$1" && echo "ok    $3" || { echo "FAIL  $3"; tail -25 "$1"; exit 1 } }
$B/SkyhandViewer --port $PORT --state-dir $S/viewer --pairing-code $CODE --seconds 2 >$S/pair.log 2>&1
$B/SkyhandViewer --port $PORT --state-dir $S/viewer --relay 127.0.0.1:$RELAY_PORT --transport tcp --simulate-direct-death 4 --seconds 26 >$S/viewer.log 2>&1 || true
need $S/host.log "through the relay: capped" "starts on the relay"
need $S/host.log "relay → direct" "moves to a direct path by itself"
need $S/host.log "direct → relay" "direct path dies: the Mac goes back to the relay"
need $S/viewer.log "direct path lost: back on the relay" "the phone follows"
(( $(grep -c "relay → direct" $S/host.log) >= 2 )) && echo "ok    finds a direct path again" || { echo "FAIL  no second switch"; exit 1 }
(( $(grep -c "authenticated, transport" $S/host.log) == 2 )) && echo "ok    all in one session" || { echo "FAIL  reconnected"; exit 1 }
grep -q "decode errors 0" $S/viewer.log && echo "ok    every picture decoded" || { echo "FAIL  decode errors"; tail -3 $S/viewer.log; exit 1 }
need $S/relay.log "session [a-z-]* started" "the relay carried it"
left() { $B/SkyhandViewer --port $PORT --state-dir $S/viewer --relay 127.0.0.1:$RELAY_PORT --relay-left }
[[ $(left) == "free relay seconds left: $LEFT" ]] && echo "ok    time left after a direct session: $LEFT" || { echo "FAIL  $(left)"; exit 1 }
# The iPhone's home screen, connected without the picture (the Mac only pretends to do as it is told).
cp docs/media/scene-displays.jpg $S/host/pretend-desktop
$B/SkyhandViewer --port $PORT --state-dir $S/viewer --relay 127.0.0.1:$RELAY_PORT --home-link ${LINK_SECONDS:-3} >$S/link.log 2>&1 || true
need $S/link.log "through the relay" "the home screen connects through the relay"
need $S/link.log "hide the screen done" "the Mac takes an order there"
need $S/link.log "hidden true" "and tells its new state"
need $S/link.log "desktop picture .* 1120x" "and sends its desktop picture"
need $S/link.log "still there" "and stays connected"
[[ $(left) == "free relay seconds left: $LEFT" ]] && echo "ok    time left after that: $LEFT" || { echo "FAIL  $(left)"; exit 1 }
# Somebody's own relay, with a key it made itself: the Mac takes it from its settings, the phone checks the key.
kill ${PIDS[2]}; wait ${PIDS[2]} 2>/dev/null || true
OWN_PORT=$((RELAY_PORT + 5))
SKYHAND_RELAY_TLS_DIR=$PWD/$S/keys scripts/relay-tls-keys.sh relay.test >/dev/null
$S/skyhand-relay -listen 127.0.0.1:$OWN_PORT -tls-cert $S/keys/tls.crt -tls-key $S/keys/tls.key 2>$S/own.log & PIDS+=$!
sleep 0.5
KEY=$(grep -oE "#[A-Za-z0-9_-]{43}$" $S/own.log); [[ -n $KEY ]] || { echo "FAIL  the relay did not print its key"; cat $S/own.log; exit 1 }
OWN="127.0.0.1:$OWN_PORT$KEY"
print -r -- "$OWN" > $S/host/own-relay
$B/SkyhandHost --test-pattern --port $PORT --allow-sleep --state-dir $S/host 2>$S/host-own.log & PIDS+=$!
sleep 2
need $S/host-own.log "reachable through 127.0.0.1:$OWN_PORT" "own relay: the Mac takes the one from its settings"
$B/SkyhandViewer --port $PORT --state-dir $S/viewer --relay "$OWN" --transport tcp --seconds 6 >$S/viewer-own.log 2>&1 || true
need $S/host-own.log "through the relay: capped" "a session starts on it"
need $S/host-own.log "relay → direct" "and moves to a direct path"
$B/SkyhandViewer --port $PORT --state-dir $S/viewer --relay "$OWN" --home-link 1 >$S/link-own.log 2>&1 || true
need $S/link-own.log "through the relay" "the home screen connects through it"
need $S/link-own.log "relay $OWN" "and hears which relay the Mac uses"
[[ $($B/SkyhandViewer --port $PORT --state-dir $S/viewer --relay "$OWN" --relay-left) == "free relay seconds left: no limit" ]] && echo "ok    no daily limit there" || { echo "FAIL  a limit on an own relay"; exit 1 }
WRONG="127.0.0.1:$OWN_PORT#$(head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=')"
$B/SkyhandViewer --port $PORT --state-dir $S/viewer --relay "$WRONG" --home-link 1 >$S/link-wrong.log 2>&1 || true
grep -q "through the relay" $S/link-wrong.log && { echo "FAIL  connected to a relay with another key"; exit 1 } || echo "ok    a relay with another key is refused"
RELAY_TLS_TEST=$OWN_PORT:${KEY#\#} RELAY_PLAIN_TEST=$RELAY_PORT nice swift test --filter "RelayControlTests" >$S/check.log 2>&1 \
  && ! grep -q "skipped" $S/check.log && echo "ok    the look at a new relay before it is taken" || { echo "FAIL  RelayControlTests"; grep -E "error|skipped" $S/check.log | head; exit 1 }
echo PASS
