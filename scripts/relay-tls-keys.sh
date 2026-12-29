#!/bin/zsh
# Makes the relay's TLS keys once (a live key and a spare for rotation) and prints their pins.
# The keys stay on this Mac (~/.config/skyhand-relay, mode 600) and on the relay server; apps carry only
# the pins (SKYHAND_RELAY_PINS in Config/local.env and Config/Local.xcconfig).
#   scripts/relay-tls-keys.sh <the relay server's name, e.g. relay.example.com>
set -euo pipefail
NAME=${1:?usage: scripts/relay-tls-keys.sh <the name of the relay server, e.g. relay.example.com>}
DIR=${SKYHAND_RELAY_TLS_DIR:-$HOME/.config/skyhand-relay}
mkdir -p "$DIR"; chmod 700 "$DIR"
umask 077
for k in tls backup; do
  if [[ ! -f $DIR/$k.key ]]; then
    openssl ecparam -name prime256v1 -genkey -noout -out "$DIR/$k.key"
    openssl req -new -x509 -key "$DIR/$k.key" -out "$DIR/$k.crt" -days 3650 -subj "/CN=$NAME" \
      -addext "subjectAltName=DNS:$NAME" 2>/dev/null
  fi
done
pin() { openssl pkey -in "$1" -pubout -outform DER | tail -c 65 | openssl dgst -sha256 -binary | base64; }
echo "SKYHAND_RELAY_PINS=$(pin $DIR/tls.key),$(pin $DIR/backup.key)"
