#!/bin/zsh
# The curtain's hold on the Mac's keyboard and mouse, against the real event system: what is held back, what
# the phone may do, and that the Mac never stays blocked (lock screen, hang, killed, frozen).
#   scripts/selftest-curtain.sh            about 15 s; needs Accessibility for the terminal it runs in
#   scripts/selftest-curtain.sh --freeze   also stops the whole process: all input on this Mac may pause a moment
# Nothing goes dark and the real keyboard keeps working: only keys this test posts itself count as hardware.
# The rules one by one are in Tests/RemoteProtocolTests/CurtainInputTests.swift.
set -euo pipefail
cd "${0:A:h}/.."
OUT=build/selftest-curtain
mkdir -p $OUT
for f in Sources/RemoteProtocol/CurtainInput.swift Sources/SkyhandHost/CurtainInputBlocker.swift; do
  sed '/^import RemoteProtocol$/d' $f > $OUT/${f:t}
done
swiftc -swift-version 5 -o $OUT/selftest $OUT/CurtainInput.swift $OUT/CurtainInputBlocker.swift scripts/selftest-curtain/main.swift
$OUT/selftest "$@"
