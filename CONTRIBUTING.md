# Contributing to Skyhand

Thanks for helping. Skyhand is small on purpose, so the best contributions are focused: a clear bug fix, a
measured performance gain, a missing test, a better translation, or a feature that fits a remote desktop
for your own Mac.

Before starting on anything large, open an issue so we can agree on the approach. Security
issues go through [SECURITY.md](SECURITY.md), never a public issue.

## How this repository is made

This is the open core of Skyhand. It is exported from the repository the published app is built from, and
changes accepted here are carried back there. The published app has closed parts (the hosted relay, coding
agents, Skyhand Pro) that are not in this tree; a change here must build and work without them.

## Setup

You need macOS 14 or later, Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

```bash
cp Config/Local.example.xcconfig Config/Local.xcconfig
cp Config/local.example.env      Config/local.env
```

Set `DEVELOPMENT_TEAM` and `SKYHAND_BUNDLE_ID` in `Local.xcconfig`. Both files are gitignored.

## Build and test

```bash
swift build
swift test
scripts/selftest.sh
(cd relay && go vet ./... && go test ./...)   # after a change in relay/
scripts/selftest-relay.sh                     # a whole session through a relay on this Mac
```

```bash
cd iOS && xcodegen generate
xcodebuild -project Skyhand.xcodeproj -scheme Skyhand \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## Testing changes by hand

- `SkyhandHost --test-pattern --pair` streams a synthetic pattern without Screen Recording permission and
  prints a one-time pairing link.
- `SkyhandViewer --pair '<link>'` pairs the test viewer; later runs need no link. `--seconds 5` runs
  headless and prints fps, bitrate and RTT. `--simulate-loss 0.05` drops incoming UDP to exercise FEC and
  bitrate adaptation.
- In the iOS Simulator, open a pairing link with `xcrun simctl openurl booted '<link>'`.

Use a separate `--state-dir` for experiments so you do not touch your real host key or paired devices.

## Localization

- **English in code.** Every user-facing string in Swift is written in English, using `String(localized:)`,
  `LocalizedStringKey` or `LocalizedStringResource`.
- **Thai in String Catalogs** (`.xcstrings`). Add the Thai translation in the same pull request as the new
  English string. If you cannot translate, say so in the pull request.
- No emoji in the UI.

## Style

- Follow the surrounding code. Four-space indentation, `let` over `var`, small types with clear names.
- Comments explain *why*, not what. Keep them short and in English.
- No dependencies: the package and the relay use only system frameworks and the standard library.
- After a change in `scripts/install-helper.sh`, run `scripts/embed-install-helper.sh`.
- Anything touching the handshake, the encrypted channel, pairing, the root helper or file access needs
  tests where practical and a note on the security impact.
- Never log passwords, keys, pairing codes, clipboard or file contents.
- The wire protocol stays compatible: paired devices must keep working after an update.

## Pull requests

1. Fork, branch from `main`, keep the branch focused.
2. Run `swift build`, `swift test`, and the iOS build if you touched `iOS/` or a shared target.
3. Fill in the pull request template.

By contributing, you agree that your contribution is licensed under the [Mozilla Public License 2.0](LICENSE),
like the rest of the code, and may also be used in the published Skyhand app.

## Code of conduct

This project follows the [Contributor Covenant](CODE_OF_CONDUCT.md). Be kind and assume good intent.
