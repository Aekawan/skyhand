<div align="center">

<a href="https://skyhand.sikram.co"><img src="docs/media/icon.png" alt="Skyhand icon" width="128" height="128"></a>

# Skyhand

**Your Mac, from your iPhone. Low-latency screen, real control, end-to-end encrypted, no account.**

[![Download for Mac](https://img.shields.io/badge/Download-Mac%20app-1f1f23?style=for-the-badge&logo=apple&logoColor=white&labelColor=1f1f23)](https://skyhand.sikram.co/#get)
[![iPhone app](https://img.shields.io/badge/iPhone%20app-TestFlight%20beta-0A84FF?style=for-the-badge&logo=appstore&logoColor=white)](https://skyhand.sikram.co/#get)
[![Website](https://img.shields.io/badge/skyhand.sikram.co-ECE7DD?style=for-the-badge&logo=safari&logoColor=1f1f23)](https://skyhand.sikram.co)

[![Platforms](https://img.shields.io/badge/platforms-macOS%2014%2B%20%7C%20iOS%2017%2B-0A84FF)](#-requirements)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138)](Package.swift)
[![Video](https://img.shields.io/badge/video-HEVC%20%C2%B7%2060%20fps-34C759)](#-what-you-can-do)
[![Encryption](https://img.shields.io/badge/encryption-end--to--end-BF5AF2)](#-security-model)
[![Account](https://img.shields.io/badge/account-none-34C759)](#-pairing)
[![License: MPL 2.0](https://img.shields.io/badge/license-MPL_2.0-8E8E93)](LICENSE)

English · [ภาษาไทย](README.th.md)

</div>

<p align="center">
  <a href="https://skyhand.sikram.co"><img src="docs/media/demo.gif" alt="An iPhone showing a Mac's screen live: the pointer is moved from the phone, a window is dragged, and the Mac's own screen is hidden behind the privacy curtain" width="800"></a>
</p>
<p align="center"><sub>Illustration with sample data. The approval card for a coding agent in the middle is part of the <a href="#-open-core-and-the-skyhand-app">Skyhand app</a>, not of this repository.</sub></p>

This repository is the **open core** of Skyhand: the Mac host, the protocol and its encryption, and the basic
iPhone and iPad app. You can read how your screen and your keystrokes travel, build both apps yourself and
run them without any server of ours. The app published as Skyhand is this code plus closed parts; the line
between the two is [drawn below](#-open-core-and-the-skyhand-app).

## 📑 Contents

- [🚀 What you can do](#-what-you-can-do)
- [📸 Screenshots](#-screenshots)
- [🛡️ Only use it on your own Mac](#️-only-use-it-on-your-own-mac)
- [📦 Get it](#-get-it)
- [🧩 Open core and the Skyhand app](#-open-core-and-the-skyhand-app)
- [🛠 Build from source](#-build-from-source)
- [🤝 Pairing](#-pairing)
- [🧱 Architecture](#-architecture)
- [🔌 Connection paths](#-connection-paths)
- [🔐 Security model](#-security-model)
- [📋 Requirements](#-requirements)
- [❓ FAQ](#-faq)
- [🧰 Troubleshooting](#-troubleshooting)
- [🚧 Roadmap](#-roadmap)
- [💛 Contributing](#-contributing)
- [📄 License](#-license)

---

## 🚀 What you can do

### 🖥️ See the Mac live and control it

<table>
  <tr>
    <td width="250" align="center"><img src="docs/media/phone-stream.png" alt="The Mac's screen on the iPhone with the control pad" width="220"></td>
    <td>

- **Low-latency stream.** ScreenCaptureKit capture and hardware HEVC (or H.264) encoding, up to 60 fps, over UDP with forward error correction and a bitrate that follows the network. TCP is the fallback. A still screen uses almost no bandwidth.
- **Touch, trackpad and keyboard.** A trackpad mode with acceleration, a direct-touch mode, two-finger scroll and right-click, drag and drop, pinch to zoom up to 6x. A sticky modifier bar (⌘ ⌥ ⌃ ⇧, Esc, Tab, arrows). Hardware keyboards and pointers on iPad pass straight through.
- **Type here.** Write on the phone in any language your keyboard or dictation supports, then send it to the Mac as typed text. Thai and emoji arrive whole.
- **Mac sound on the phone**, brightness and volume, lock, sleep and restart.

</td>
  </tr>
</table>

### 🕶️ Hide the Mac's own screen while you work

<table>
  <tr>
    <td width="330" align="center"><img src="docs/media/scene-curtain.jpg" alt="The Mac's display is black while the iPhone still shows the desktop" width="300"></td>
    <td>

**Privacy Curtain** turns the Mac's displays black, so nobody standing at the Mac sees what you are doing. The stream sees through it, so the iPhone still shows everything and every tap still lands.

- It stays on after you disconnect.
- It comes off from the phone, or at the Mac with the login password.
- No dimming the screen or locking the Mac to keep people from looking.

</td>
  </tr>
</table>

### 🪟 Pick the app, the window or the display

<p align="center"><img src="docs/media/scene-apps.jpg" alt="The Apps and windows list on the iPhone next to a Mac with two displays" width="820"></p>

<table>
  <tr>
    <td align="center" width="33%"><img src="docs/media/scene-switcher.jpg" alt="The Mac's app switcher held open from the iPhone" width="270"><br><sub><b>Switch apps</b><br>The Mac's own ⌘Tab panel, stepped from the phone</sub></td>
    <td align="center" width="33%"><img src="docs/media/scene-displays.jpg" alt="The iPhone showing the second display" width="270"><br><sub><b>Choose a display</b><br>Watch and control any display the Mac has</sub></td>
    <td align="center" width="33%"><img src="docs/media/scene-window.jpg" alt="The iPhone showing a single Terminal window" width="270"><br><sub><b>One window only</b><br>A single window fills the phone, even when others cover it on the Mac</sub></td>
  </tr>
</table>

Open an app that is not running, bring one forward, jump between Spaces, open Mission Control or Spotlight, all from buttons made for a thumb.

### 📋 Move things between the two

- **Clipboard, both ways.** Text, images and files. Entries a password manager marks as concealed are skipped.
- **Files, both ways.** Browse the Mac's common folders, download into the Files app, upload photos, videos and files. A name clash never overwrites.
- **Send to Mac.** Quick replies (`y`, `n`, Enter, Esc, Ctrl-C), saved snippets, one-time codes, a link to open on the Mac, and a hidden field for passwords that is typed as keystrokes and never goes through the clipboard.

### 🔎 Read and watch the screen

- **Select an area, then decide.** Drag a box over any part of the Mac's screen to copy its text (Apple Vision, Thai and English), save it as a picture, translate it on device, or capture a long scrolling page.
- **Watch an area.** "Tell me when this log says *succeeded*", or "when this stops changing". The Mac watches and the phone gets a notification.

### 🏠 Your Mac, before you open its screen

- **The home screen shows the Mac you own.** The Mac says which model and colour it is, and the app draws that one, with its own desktop picture.
- **See how it is doing** without opening its screen: locked or not, screen hidden, battery.
- **Manage it from there:** lock it, put it to sleep, hide its screen, turn the screen light off, or mute it.

### 🧳 Away from the desk

<table>
  <tr>
    <td width="230" align="center"><img src="docs/media/away.jpg" alt="The Use away from home screen" width="200"></td>
    <td>

- **Routes itself.** The same Wi-Fi, global IPv6, a port your router opens (PCP, NAT-PMP, UPnP), Tailscale, or a relay you point it at. See [Connection paths](#-connection-paths).
- **Unlock from the phone.** An optional root helper types the Mac's password at the lock screen or login window and can do a one-time FileVault restart. The password stays in the iPhone's Keychain, and reading it takes Face ID or the passcode.
- **Reconnects by itself** after a network change, and remembers the path that worked.
- **Widget and Siri**, in English and Thai.

</td>
  </tr>
</table>

## 📸 Screenshots

The basics, as this repository builds them:

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/media/stream-basic.jpg" alt="Live screen and control" width="200"><br><sub><b>Live screen and control</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/apps.jpg" alt="Apps and windows" width="200"><br><sub><b>Apps and windows</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/curtain.jpg" alt="Privacy curtain" width="200"><br><sub><b>Privacy Curtain</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/away.jpg" alt="Away from home" width="200"><br><sub><b>Away from home</b></sub></td>
  </tr>
</table>

Added by the Skyhand app ([not in this repository](#-open-core-and-the-skyhand-app)):

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/media/approve.jpg" alt="Approve an agent's step" width="160"><br><sub><b>Approve an agent's step</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/wall.jpg" alt="Agent Wall" width="160"><br><sub><b>Agent Wall</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/proof.jpg" alt="Proof card" width="160"><br><sub><b>Proof card</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/lease.jpg" alt="Delegation lease" width="160"><br><sub><b>Delegation lease</b></sub></td>
  </tr>
</table>

All pictures are of the Skyhand app with sample data. More at **[skyhand.sikram.co](https://skyhand.sikram.co)**.

## 🛡️ Only use it on your own Mac

A paired phone can see and control the whole Mac. Use Skyhand only on a Mac you own, or one whose owner has given you permission.

- **Don't install it because someone called or messaged you**, even if they say they are from your bank, the police or tech support. Don't let them scan your pairing QR code, and don't send anyone a picture of it. We never contact you to ask you to pair a device.
- **See who is connected.** Open the Skyhand menu in the Mac's menu bar. It shows the name of the connected device, and **Disconnect** cuts it off right away.
- **See a device you don't know?** Open **Paired devices**, choose **Unpair…**, then change your Mac's password.

Don't use Skyhand to secretly watch or control someone else's computer. It may be against the law. To report misuse, write to support@sikram.co.

## 📦 Get it

| | |
|---|---|
| **Mac app** | A notarized disk image is on **[skyhand.sikram.co](https://skyhand.sikram.co/#get)**. It keeps itself up to date. This is the published app: this code plus the closed parts. |
| **iPhone and iPad app** | A public beta through Apple’s TestFlight, with a limited number of places: the link is on **[skyhand.sikram.co](https://skyhand.sikram.co/#get)**. The App Store version is in review. Or [build it from source](#-build-from-source). |
| **From source** | Everything in this repository builds and runs by itself: see [Build from source](#-build-from-source). |

## 🧩 Open core and the Skyhand app

| | In this repository | Skyhand app |
|---|:---:|:---:|
| Mac host: capture, encoding, input, services | ✅ | ✅ |
| Protocol, pairing, handshake, encryption | ✅ | ✅ |
| iPhone and iPad app: screen, control, keyboard, typing | ✅ | ✅ |
| Clipboard and file transfer, both ways | ✅ | ✅ |
| Apps, windows, displays, Spaces | ✅ | ✅ |
| Screen text, long captures, watching an area | ✅ | ✅ |
| Privacy Curtain | ✅ | ✅ |
| Unlock helper, FileVault restart | ✅ | ✅ |
| Pairing by QR code or the same Apple Account | ✅ | ✅ |
| Widget and Siri shortcut | ✅ | ✅ |
| A relay you run yourself: the server and the apps’ side | ✅ | ✅ |
| Our hosted relay (Skyhand Wind) | — | ✅ |
| Notifications through Apple’s push service | — | ✅ |
| Coding agents: tasks, approvals on the phone, command mode | — | ✅ |
| Agent Wall, Proof Cards, Delegation Lease, Rewind | — | ✅ |
| Live Activity | — | ✅ |
| Skyhand Pro and in-app purchases | — | ✅ |

The code here builds and runs without the closed parts. It speaks the same protocol as the published app
(version 5) and ignores the messages of features it does not have. Bundle ids in this tree are placeholders
(`com.example.skyhand…`), so a build of it never claims to be the official app.

## 🛠 Build from source

```bash
swift build
swift test
scripts/selftest.sh          # pairing, UDP with loss, H.264, TCP, an unpaired device refused; no permissions needed
```

**1. Local configuration.** Both files are gitignored, so nothing personal is committed. Use your own bundle ids.

```bash
cp Config/Local.example.xcconfig Config/Local.xcconfig   # DEVELOPMENT_TEAM, SKYHAND_BUNDLE_ID
cp Config/local.example.env      Config/local.env         # SIGN_IDENTITY (optional)
```

**2. Mac app.**

```bash
scripts/make-app.sh                 # build, sign and install ~/Applications/Skyhand.app
scripts/make-app.sh --login-agent   # and start it at login
```

Then turn on **Screen Recording** and **Accessibility** for Skyhand in System Settings › Privacy & Security.
Sign with a real certificate: with an ad-hoc signature macOS forgets both permissions after every rebuild.

**3. iPhone app.**

```bash
brew install xcodegen
cd iOS && xcodegen generate && open Skyhand.xcodeproj
```

Pick your device and run the `Skyhand` scheme. The `.xcodeproj` is generated and gitignored: change
`iOS/project.yml`, not the project file.

**4. Optional: the unlock helper** (unlock from the phone, FileVault restart).

```bash
sudo /bin/zsh -f scripts/install-helper.sh               # install; shows who signed the helper and asks
sudo /bin/zsh -f scripts/install-helper.sh --uninstall
```

| Path | What lives there |
|---|---|
| `Sources/RemoteProtocol` | Wire format, pairing and handshake, the encrypted channel, UDP packetizer and FEC, NAT probing |
| `Sources/RemoteMedia` | CoreMedia helpers |
| `Sources/RemoteClient` | The client shared by the iPhone app and the test viewer |
| `Sources/SkyhandHost` | The Mac host (menu bar app) and its root helper mode |
| `Sources/SkyhandViewer` | Command-line and windowed test client for the Mac |
| `Tests/` | Unit tests |
| `relay/` | The relay server (Go, standard library only) and how to run it |
| `iOS/` | iPhone and iPad app and widget (XcodeGen `project.yml`) |
| `Localization/` | The Mac host's String Catalog (English, Thai) |
| `scripts/` | Build, install and self-test scripts |
| `Config/` | Configuration examples; your own values go in gitignored copies |

## 🤝 Pairing

**With a QR code.**

1. On the Mac, open the Skyhand menu and choose **Pair a new iPhone…**. A QR code appears.
2. On the phone, tap **Pair a Mac** and scan it.
3. Done. Pairing does not expire, and the app connects to your last Mac by itself next time.

**With the same Apple Account, no code to scan.** When the Mac and the iPhone are signed in to the same
Apple Account with iCloud Keychain on, the Mac appears in the app by itself. The first time you confirm
with Face ID on the iPhone and **Allow** on the Mac. The Mac keeps one entry in your iCloud Keychain, which
Apple encrypts end to end; Skyhand runs no server for this. A Mac app you build yourself needs a
provisioning profile to join the shared Keychain group (see the top of `scripts/make-app.sh`).

Unpair a phone from the Mac's menu. If the Mac's key ever changes, the app stops and says so.

## 🧱 Architecture

```mermaid
flowchart LR
  subgraph Phone["iPhone / iPad"]
    App["Skyhand app<br/>(SwiftUI, RemoteClient)"]
    Widget["Widget + Siri"]
    KC[("Keychain<br/>device key, Mac password")]
  end

  subgraph Mac["Mac"]
    Host["Skyhand host (menu bar app)<br/>ScreenCaptureKit, VideoToolbox,<br/>input, clipboard, files, OCR"]
    Helper["Root helper (optional)<br/>unlock, FileVault restart"]
  end

  Relay["A relay (optional,<br/>relay/)"]

  App <-- "TCP control + UDP video<br/>sealed with session keys" --> Host
  App -. "sealed unlock request" .-> Helper
  Host <-- "local socket,<br/>code signature checked" --> Helper
  App -. "when no direct path exists" .- Relay
  Relay -. "outbound link from the Mac" .- Host
  Widget --> App
  KC --- App
```

| Package target | Role |
|---|---|
| `RemoteProtocol` | Wire format, pairing and handshake, `SecureChannel`, UDP packetizer with FEC, NAT probing. Shared by macOS and iOS. |
| `RemoteMedia` | CoreMedia helpers for building sample buffers and parameter sets. |
| `RemoteClient` | Client used by the iPhone app and the test viewer. |
| `SkyhandHost` | The Mac host: capture, encode, server, input injection, services, root helper mode. |
| `SkyhandViewer` | Command-line and windowed test client for development. |

## 🔌 Connection paths

The phone tries paths in order and keeps the first that answers:

1. **Same Wi-Fi.** Straight to the Mac's LAN address.
2. **Direct over the internet.** Global IPv6, a router port mapping (PCP, NAT-PMP or UPnP), Tailscale, or NAT traversal with a relay as the meeting point.
3. **Relay.** If nothing direct works and a relay is set, traffic flows through it and moves to a direct path inside the same session when it can.

A build of this tree has no relay until you set one, in the Mac app under Settings › Connection or at build time
(`SKYHAND_RELAY_FALLBACK`). The relay only forwards
bytes that are already encrypted end to end with keys it never sees. It can drop or delay a connection; it
cannot watch the screen or send input. To run your own, on any small server: [relay/README.md](relay/README.md).

Ports: host `7420` TCP and UDP, root helper `7421` TCP (both configurable).

## 🔐 Security model

Pairing is equivalent to handing someone your logged-in Mac: a paired phone sees the screen, sends input,
reads and writes files and uses the clipboard. Everything below is in this repository to be read.

- **Pairing in person.** The QR code holds the Mac's addresses, its public key fingerprint and a 128-bit one-time code (valid 10 minutes, single use, withdrawn after 5 failed attempts). The code never crosses the network: both sides prove they know it with an HMAC bound to the handshake transcript. No server can add a device.
- **Identities.** Each device has an Ed25519 key made on the device. The phone's key lives in the iOS Keychain (this device only, not backed up). The Mac's key is a 0600 file in the user's state folder.
- **Handshake.** Both sides sign a transcript that includes the protocol version, fresh X25519 ephemeral keys and nonces. The phone pins the Mac's key; the Mac accepts only paired phones.
- **Transport.** Every frame and datagram after the handshake is sealed with ChaCha20-Poly1305, with separate keys per direction and per transport, counter nonces and a replay window. Keys ratchet forward during long sessions and old keys are erased.
- **The Mac's password.** It is kept in the iPhone's Keychain, on this device only and never in iCloud, and every read needs Face ID or the passcode. At the moment you unlock it goes straight to the helper on the Mac, sealed with keys from a fresh handshake, and is typed once. The Mac keeps it in memory only: it is not written to disk or to a log.
- **Root helper scope.** The optional helper serves only paired phones and does three things: report lock state, type the password at the lock screen or login window, and do a one-time FileVault restart. It is rate-limited and only talks to a Skyhand host signed by the same developer team.

Report security problems privately, as [SECURITY.md](SECURITY.md) describes.

## 📋 Requirements

| | Minimum |
|---|---|
| Mac host | macOS 14 or later, Apple silicon or Intel with hardware HEVC encoding |
| iPhone / iPad | iOS / iPadOS 17 or later |
| Build tools | Xcode 16 or later (Swift 6.0 toolchain), [XcodeGen](https://github.com/yonaskolb/XcodeGen) for the iOS project |
| Signing | An Apple Developer account for the iPhone app; a Developer ID or Apple Development certificate on the Mac is recommended |

## ❓ FAQ

**Does Skyhand need an account or a cloud service?**
No. You pair with a QR code, or through your own iCloud Keychain when both devices are on the same Apple Account. A relay is optional.

**Is what I build from here the same as the app on the website?**
The same host, protocol and basic iPhone app. The published app adds the parts listed under [Open core and the Skyhand app](#-open-core-and-the-skyhand-app).

**Can Skyhand connect to Windows or Linux?**
No. The host is macOS only. The client is iPhone and iPad.

**Does it work when the Mac is asleep or off?**
Skyhand keeps the Mac from idle-sleeping while it runs. It cannot wake a Mac that is fully asleep or shut down. After a restart, the helper keeps the login window reachable so you can unlock from the phone.

**Can someone at the Mac see what I do?**
Not with the Privacy Curtain on. They see a black screen; your stream sees through it.

## 🧰 Troubleshooting

| Symptom | Try |
|---|---|
| Black screen or no picture | Grant Screen Recording to Skyhand, then quit and reopen it. Run `--check-permissions`. |
| Taps and typing do nothing | Grant Accessibility to Skyhand. After a rebuild with a different signature, remove and re-add it. |
| Permissions reset after every build | You are signing ad hoc. Set `SIGN_IDENTITY` or install a development certificate. |
| Choppy video | Switch to TCP on lossy networks, lower `--bitrate` or use `--scale 0.5`. |
| Unlock says the helper is unreachable | Install it with `scripts/install-helper.sh`, and make sure port 7421 is reachable on the path you use. |
| The Mac does not appear by itself on the iPhone | Both devices need the same Apple Account with iCloud Keychain on. Give it a minute, or pair with the QR code. |

Logs: Mac host `~/Library/Logs/Skyhand/host.log`, helper `/Library/Logs/Skyhand-helper.log`. Neither
contains passwords, keys, pairing codes or clipboard text. `scripts/selftest.sh` runs an end-to-end
check on one Mac without any permissions, and `SkyhandViewer --help` describes the command-line client.

## 🚧 Roadmap

- "Tap this button" list for system dialogs, and drop a file onto the app under the pointer
- Secure Enclave key for the phone identity
- More unit tests beyond the protocol layer

## 💛 Contributing

Contributions are welcome: a clear bug fix, a measured performance gain, a missing test, a better
translation. Read [CONTRIBUTING.md](CONTRIBUTING.md) and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md), and
report security problems privately as [SECURITY.md](SECURITY.md) describes.

## 📄 License

The code is under the [Mozilla Public License 2.0](LICENSE). In short: use it, change it, and combine it with
code of your own under any license; publish your changes to these files under the same license when you pass
them on. The license text is what counts.

The Skyhand and Sikram names, icons and the pictures in `docs/media` are not covered by it. Forks should use their
own name, artwork and bundle ids.
