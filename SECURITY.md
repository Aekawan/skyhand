# Security Policy

Skyhand controls a Mac remotely, can type its password, and can run a root helper. We take reports
seriously and appreciate careful, private disclosure.

## Reporting a vulnerability

**Do not open a public issue, discussion or pull request for a security problem.**

Report privately through GitHub's private vulnerability reporting: the **Security** tab of this repository,
**Report a vulnerability**.

Please include what is affected (Mac host, root helper, iPhone app, relay, scripts) with the
version or commit, steps to reproduce or a proof of concept, and the impact as you see it: what an attacker
needs (network position, a paired phone, local code execution, and so on).

Please do not access data that is not yours or test against devices you do not own.

## Scope

In scope:

- The handshake, pairing, the encrypted channel and every message after it (`Sources/RemoteProtocol`).
- The Mac host (`Sources/SkyhandHost`), including input injection, file and clipboard services and the
  privacy curtain.
- The root helper (`--unlock-helper` mode) and `scripts/install-helper.sh`.
- The iPhone app and widget (`iOS/`), including Keychain use and pairing links.
- The relay server (`relay/`): what it can learn, and what one sender can do to everybody else on it.
- Build and install scripts.

Out of scope:

- Problems that need an already-unlocked, already-paired phone acting as intended (see below).
- Denial of service that requires a privileged network position, unless it is cheap and remote.
- Vulnerabilities in macOS, iOS, Tailscale or other third-party software. Please report those upstream.

## What a paired phone can do, by design

Pairing is equivalent to handing someone your logged-in Mac. A paired phone can:

- See the screen and hear the sound, and send any mouse and keyboard input.
- Read and write files anywhere the Mac user can, and send and receive the clipboard.
- Lock, sleep, restart and shut down the Mac.
- With the root helper installed: learn the lock state, unlock the Mac with the password stored on the
  phone, and perform a FileVault restart.

There are no per-capability permissions. Revocation is unpairing from the Mac's menu, which ends a live
session of that phone within a second. Protect the phone accordingly: a passcode and Face ID.
