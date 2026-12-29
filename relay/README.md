# skyhand-relay

The optional meeting point Skyhand uses when the phone cannot reach the Mac directly: another network, no open
port, no Tailscale. One static Go binary, standard library only, nothing written to disk.

## Run your own

You need a small server with a public address, and Go 1.26.12 or later on any computer to build it (older versions have known weaknesses in their TLS code; Go fetches the right one by itself unless you turned that off).

**1. Build** for the server (`GOARCH=arm64` for an ARM one).

```bash
cd relay
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags='-s -w' -o skyhand-relay-linux .
```

**2. Make its key.** The apps use somebody's own relay only over TLS. A certificate from a public authority works
too; then skip this step.

```bash
SKYHAND_RELAY_TLS_DIR=~/my-relay ../scripts/relay-tls-keys.sh relay.example.com
```

**3. Copy to the server** the binary, `~/my-relay/tls.crt`, `~/my-relay/tls.key` and `skyhand-relay.service`, and
there:

```bash
sudo install -m 755 skyhand-relay-linux /usr/local/bin/skyhand-relay
sudo install -d -m 700 /etc/skyhand-relay
sudo install -m 600 tls.crt tls.key /etc/skyhand-relay/
sudo install -m 644 skyhand-relay.service /etc/systemd/system/
sudo nano /etc/systemd/system/skyhand-relay.service     # take the three TLS lines from its comment
sudo systemctl daemon-reload && sudo systemctl enable --now skyhand-relay
journalctl -u skyhand-relay -n 20
```

**4. Open TCP and UDP 7443** in the server's firewall and at your provider. Without UDP everything works, but
sessions stay on the relay instead of moving to a direct path.

**5. Tell the apps.** The log has a line `address for the Mac's settings: <this server's name>#…`. What follows
the `#` is the relay's public key (a hash, not a secret): with it the apps accept this server and no other.

- Mac: Skyhand › Settings › Connection › Server: *My own*, paste the address, *Check and use*.
- iPhone: the address comes with the pairing code; the app shows it and asks first.

| Flag | Default | Meaning |
|---|---|---|
| `-listen` | `:7443` | TCP address for Macs and phones; the same port on UDP is the meeting point |
| `-tls-cert`, `-tls-key` | empty | PEM certificate and key; empty: no TLS, for tests on your own machine |

To try it all on one Mac, without a server: `scripts/selftest-relay.sh`.

## How it works

1. The Mac keeps one outgoing connection to the relay and proves, by signing a challenge with its key, that its id
   is its own. The id is the first 16 bytes of the SHA-256 of its public key, in hex.
2. A phone asks for that id. The relay has the Mac open a second connection and passes bytes between the two.
3. Both then send a small packet to the relay's UDP port and learn each other's public address from it. If their
   networks allow it, they go on directly, within the same session, and only a small control link stays here.

The wire format is at the top of [`main.go`](main.go).

This is the relay the Skyhand app's own service runs too. What that service adds is not here: it checks passes of
Skyhand Pro, limits the time without one, and sends notifications with the app's push key. [`service.go`](service.go)
is what this relay does in their place: it reads a pass and drops it, sets no time limit, and says that it sends no
notifications.

## What it can and cannot see

| It sees | It never sees |
|---|---|
| The network addresses of the Mac and the phone | The private keys, or the keys of a session |
| The Mac's id; and as a session starts, the names and public keys of both devices | Screen, sound, input, clipboard, files |
| Session ids, and local addresses offered for a direct path | The Mac's password |
| When, how long and how much | |

The two apps introduce themselves before they share a key, so their names and public keys pass through in the
clear. This relay doesn't keep or log them; whoever runs a relay could. Everything after that is sealed end to end
between the two devices, whose keys were exchanged at pairing. A bad relay can drop, delay or refuse connections,
and cannot pass for either side.

**Its log** goes to standard output: a Mac coming online (the first 8 characters of its id, no address), the start
and end of a session with its length and size, and a summary every few minutes. If you run a relay for others, tell
them, and keep the log no longer than you say: `skyhand-relay-journald.conf` is an example for systemd.

## Limits

They keep one sender from taking the relay away from everybody else: connections and Macs per address, waiting
sessions per Mac, new Macs per hour, session length, data per Mac and day, and packets through the meeting point.
The numbers are constants at the top of `main.go`, `limits.go` and `load.go`. Addresses count as one for an
IPv6 /64. All counts are in memory and start over with the relay.

Anybody who knows the address of your relay can use it for their own Mac. It has no list of allowed Macs; use the
firewall if you want one.
