## What and why

<!-- What does this change, and why is it needed? Link the issue: "Fixes #123". -->

## How it was tested

<!-- Commands you ran and what you checked by hand (devices, macOS / iOS versions, connection path). -->

- [ ] `swift build` and `swift test`
- [ ] iOS build (`cd iOS && xcodegen generate && xcodebuild ...`), if `iOS/` or shared targets changed
- [ ] `scripts/selftest.sh`, if the protocol, host or client changed

## Screenshots

<!-- For UI changes: before and after, English and Thai if text changed. -->

## Checklist

- [ ] User-facing strings are English in code, with Thai added to the String Catalogs
- [ ] No personal data: no Team IDs, personal bundle ids, host names, IP addresses, keys or user paths
- [ ] Nothing sensitive is logged (passwords, keys, pairing codes, clipboard or file contents)
- [ ] The wire protocol is unchanged, or the change is compatible with paired devices

## Security impact

<!-- Does this touch pairing, the handshake, the encrypted channel, the root helper, files or clipboard?
     If yes, describe what a paired phone or a local process can now do that it could not before. Otherwise write "None". -->
