#!/bin/zsh
# Builds Skyhand.app and installs it in ~/Applications, so Screen Recording / Accessibility
# belong to the app (bundle id com.example.skyhand.mac) rather than to your terminal.
#
# Signing: uses your "Developer ID Application" (or "Apple Development") certificate when one is in
# the keychain. A real certificate keeps the app's identity stable, so macOS permissions survive
# rebuilds — important when you're not at the Mac to click "Allow" again. Override with
# SIGN_IDENTITY="…", or SIGN_IDENTITY=- for ad-hoc (permissions must then be re-granted after each build).
#
# Pairing for devices on the same Apple Account (iCloud Keychain) needs two more things in
# Config/local.env, because macOS only lets an app into a shared Keychain group with a provisioning profile:
#   SKYHAND_MAC_PROFILE    a provisioning profile for the app id <TEAMID>.com.example.skyhand.mac that matches
#                          the signing certificate (a "Developer ID" profile for a Developer ID certificate)
#   SKYHAND_PAIRING_GROUP  the group the iPhone app has too: <TEAMID>.<iPhone bundle id>.pairing
# Without them the app is built as before, and that one setting shows as not available.
#
#   scripts/make-app.sh                 build + install
#   scripts/make-app.sh --login-agent   …and start it now, at every login, and after a crash
#   scripts/make-app.sh --build-only    build and sign into DEST (default build/dev) and stop there:
#                                       nothing on this Mac is installed, stopped, replaced or restarted
#
# For a download (scripts/release-mac.sh sets these): SKYHAND_PACKAGE=1 does the same as --build-only,
# for both Mac architectures and with a secure timestamp, into DEST (default build/release).
# SKYHAND_VERSION and SKYHAND_BUILD set the version.
#
# Updates (Sparkle). The app looks for updates only when it was made with SKYHAND_PACKAGE=1 or
# --build-only AND SKYHAND_SPARKLE_PUBLIC_KEY (Config/local.env; scripts/sparkle-key.sh makes the key) and
# SKYHAND_DOWNLOAD_URL (where the feed is published) are set AND SKYHAND_NO_UPDATER is not. Only such a build has Sparkle in it: scripts/sparkle-fetch.sh
# downloads the framework (a pinned version, checked against a pinned SHA-256), the build links it, and
# it is put inside the app and signed. Sparkle is not a dependency in Package.swift, so every other
# build (swift build, the iPhone app, the copy this script installs from source) downloads nothing and
# has no updater. The copy installed from source must not have one anyway: every release would look
# like an update to it. The feed is <SKYHAND_DOWNLOAD_URL>/appcast.xml, written by scripts/appcast.sh.
#
# The build number (CFBundleVersion) is what Sparkle compares, so every release must have a higher one
# than the release before. The rule, one for a build by hand and for the tag workflow alike:
#   CFBundleVersion = major × 10000 + minor × 100 + patch      (1.0.1 → 10001, 1.2.0 → 10200)
# It rises exactly when the version does, and scripts/appcast.sh refuses to publish a build number that
# is not above every one already in the feed. SKYHAND_BUILD overrides it; do that only to go higher.
set -euo pipefail
cd "${0:A:h}/.."
BUILD_ONLY=
LOGIN_AGENT=
for arg in "$@"; do
  case $arg in
    --build-only) BUILD_ONLY=1 ;;
    --login-agent) LOGIN_AGENT=1 ;;
    *) echo "usage: scripts/make-app.sh [--login-agent | --build-only]"; exit 1 ;;
  esac
done
# Local settings (relay address, signing identity): Config/local.env, see Config/local.example.env.
[[ -f Config/local.env ]] && source Config/local.env
SKYHAND_RELAY_FALLBACK=${SKYHAND_RELAY_FALLBACK:-}
SKYHAND_RELAY_ADDRESS=${SKYHAND_RELAY_ADDRESS:-}
SKYHAND_RELAY_PINS=${SKYHAND_RELAY_PINS:-}
SKYHAND_MAC_PROFILE=${SKYHAND_MAC_PROFILE:-}
SKYHAND_PAIRING_GROUP=${SKYHAND_PAIRING_GROUP:-}
SKYHAND_SPARKLE_PUBLIC_KEY=${SKYHAND_SPARKLE_PUBLIC_KEY:-}
# Public address of the download folder; no default here (scripts/release-mac.sh gives the official one).
SKYHAND_DOWNLOAD_URL=${SKYHAND_DOWNLOAD_URL:-}
BUNDLE_ID=com.example.skyhand.mac
# A stand-in id for trying an update on a throwaway copy (--build-only only; see docs/RELEASING.md).
[[ -n $BUILD_ONLY && -n ${SKYHAND_TEST_BUNDLE_ID:-} ]] && BUNDLE_ID=$SKYHAND_TEST_BUNDLE_ID
VERSION=${SKYHAND_VERSION:-0.4}
[[ $VERSION =~ '^[0-9]+(\.[0-9]+){1,2}$' ]] || { echo "SKYHAND_VERSION must look like 1.0 or 1.0.1 (got: $VERSION)"; exit 1 }
# The build number rule from the top of this file.
PARTS=(${(s:.:)VERSION})
(( ${PARTS[2]} < 100 && ${PARTS[3]:-0} < 100 )) || { echo "the minor and patch numbers must stay below 100 (build number rule): $VERSION"; exit 1 }
BUILD=${SKYHAND_BUILD:-$(( PARTS[1] * 10000 + PARTS[2] * 100 + ${PARTS[3]:-0} ))}
[[ $BUILD =~ '^[0-9]+$' ]] || { echo "SKYHAND_BUILD must be a whole number (got: $BUILD)"; exit 1 }
PACKAGE=${SKYHAND_PACKAGE:-}
ARCHS=()
TIMESTAMP=--timestamp=none
if [[ -n $PACKAGE ]]; then
  ARCHS=(--arch arm64 --arch x86_64 -Xswiftc -DSKYHAND_PACKAGE)
  TIMESTAMP=--timestamp      # Apple's notary service refuses a signature without one
  DEST=${DEST:-build/release}
elif [[ -n $BUILD_ONLY ]]; then
  DEST=${DEST:-build/dev}
fi
# Only a build that is not installed here looks for updates, and only with a key to check them against.
UPDATES=
if [[ -n $PACKAGE || -n $BUILD_ONLY ]] && [[ -n $SKYHAND_SPARKLE_PUBLIC_KEY && -n $SKYHAND_DOWNLOAD_URL && -z ${SKYHAND_NO_UPDATER:-} ]]; then
  [[ $SKYHAND_SPARKLE_PUBLIC_KEY =~ '^[A-Za-z0-9+/]{43}=$' ]] \
    || { echo "SKYHAND_SPARKLE_PUBLIC_KEY is not a base64 Ed25519 public key (scripts/sparkle-key.sh prints it)"; exit 1 }
  UPDATES=1
fi
# With updates, the build is told where the fetched Sparkle.framework is. The source compiles its
# updater only when it can see the framework (#if canImport(Sparkle), Updater.swift). The link is weak,
# so the same binary still starts where the framework is not beside it: the root unlock helper is a
# lone copy of it in /Library/PrivilegedHelperTools.
SPARKLE_DIR=
SPARKLE_FLAGS=()
if [[ -n $UPDATES ]]; then
  SPARKLE_DIR=$(scripts/sparkle-fetch.sh)
  SPARKLE_SLICE=$SPARKLE_DIR/Sparkle.xcframework/macos-arm64_x86_64
  [[ -d $SPARKLE_SLICE/Sparkle.framework ]] || { echo "no Sparkle.framework in $SPARKLE_SLICE"; exit 1 }
  SPARKLE_FLAGS=(-Xswiftc -F$SPARKLE_SLICE -Xlinker -F$SPARKLE_SLICE -Xlinker -weak_framework -Xlinker Sparkle)
fi
swift build -c release $ARCHS $SPARKLE_FLAGS --product SkyhandHost
BIN=$(swift build -c release $ARCHS $SPARKLE_FLAGS --show-bin-path)/SkyhandHost
DEST=${DEST:-$HOME/Applications}
APP=$DEST/Skyhand.app
# Before the rename the app's id was local.macremote.host: its login agent and running copy are replaced below.
OLD_LABEL=local.macremote.host
if [[ -z ${SIGN_IDENTITY:-} ]]; then
  SIGN_IDENTITY=$(security find-identity -v -p codesigning | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)
  [[ -z $SIGN_IDENTITY ]] && SIGN_IDENTITY=$(security find-identity -v -p codesigning | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"' || true)
  [[ -z $SIGN_IDENTITY ]] && SIGN_IDENTITY=-
fi
mkdir -p $DEST
# Entitlements: the plain ones, plus the shared Keychain group when a profile allows it.
ENTITLEMENTS=assets/Host.entitlements
PAIRING_GROUP=
if [[ -n $SKYHAND_MAC_PROFILE && -n $SKYHAND_PAIRING_GROUP ]]; then
  [[ -f $SKYHAND_MAC_PROFILE ]] || { echo "SKYHAND_MAC_PROFILE: no such file: $SKYHAND_MAC_PROFILE"; exit 1 }
  [[ $SIGN_IDENTITY != - ]] || { echo "pairing through iCloud needs a real signing certificate, not ad-hoc"; exit 1 }
  PROFILE_PLIST=$(mktemp)
  security cms -D -i $SKYHAND_MAC_PROFILE > $PROFILE_PLIST
  TEAM=$(/usr/libexec/PlistBuddy -c "Print :TeamIdentifier:0" $PROFILE_PLIST)
  APP_ID=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" $PROFILE_PLIST 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Print :Entitlements:application-identifier" $PROFILE_PLIST)
  rm -f $PROFILE_PLIST
  [[ $APP_ID == $TEAM.$BUNDLE_ID || $APP_ID == "$TEAM.*" ]] \
    || { echo "the profile is for $APP_ID, not $TEAM.$BUNDLE_ID"; exit 1 }
  [[ $SKYHAND_PAIRING_GROUP == $TEAM.* ]] || { echo "SKYHAND_PAIRING_GROUP must start with $TEAM."; exit 1 }
  PAIRING_GROUP=$SKYHAND_PAIRING_GROUP
  ENTITLEMENTS=$(mktemp)
  cp assets/Host.entitlements $ENTITLEMENTS
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM.$BUNDLE_ID" \
    -c "Add :com.apple.developer.team-identifier string $TEAM" \
    -c "Add :keychain-access-groups array" -c "Add :keychain-access-groups:0 string $PAIRING_GROUP" $ENTITLEMENTS
fi
# Put the new app together next to the old one, and only swap once it is signed and starts: a copy that
# macOS refuses to launch must never replace the one somebody may be connected through.
FINAL_APP=$APP
STAGE=$DEST/.skyhand-new
rm -rf $STAGE
APP=$STAGE/Skyhand.app
mkdir -p $APP/Contents/MacOS
if [[ -n $PACKAGE ]]; then
  # The debug map names every source folder of the Mac it was built on, account name included.
  cp $BIN $STAGE/program
  strip -S $STAGE/program 2> >(grep -v 'invalidate the code signature' >&2 || true)
  ! grep -qaF "$PWD" $STAGE/program || { echo "the program still holds the path of this folder ($PWD)"; exit 1 }
  BIN=$STAGE/program   # for the app and, further down, for the helper
fi
cp $BIN $APP/Contents/MacOS/Skyhand
mkdir -p $APP/Contents/Resources && cp assets/AppIcon.icns $APP/Contents/Resources/AppIcon.icns
SPARKLE=$APP/Contents/Frameworks/Sparkle.framework
if [[ -n $UPDATES ]]; then
  # Sparkle.framework goes in Contents/Frameworks, and only the app's own executable is told to look
  # there. The helper copy below gets no such path: it is the same binary, Sparkle is linked weakly,
  # and as a lone root-owned file it must start without any framework.
  RPATHS=$(otool -l $APP/Contents/MacOS/Skyhand)
  [[ $RPATHS == *'@executable_path/../Frameworks'* ]] \
    || install_name_tool -add_rpath @executable_path/../Frameworks $APP/Contents/MacOS/Skyhand \
         2> >(grep -v 'invalidate the code signature' >&2 || true)
  mkdir -p $APP/Contents/Frameworks
  ditto $SPARKLE_SLICE/Sparkle.framework $SPARKLE   # ditto keeps the framework's symlinks; its *.lproj folders hold Sparkle's own translations
  # Headers and module maps are for building against the framework, not for running it.
  rm -rf $SPARKLE/Headers $SPARKLE/PrivateHeaders $SPARKLE/Modules \
    $SPARKLE/Versions/B/Headers $SPARKLE/Versions/B/PrivateHeaders $SPARKLE/Versions/B/Modules
  # Sparkle's licence asks that its notice goes with every copy (docs/THIRD-PARTY-NOTICES.md).
  cp $SPARKLE_DIR/LICENSE $APP/Contents/Resources/Sparkle-LICENSE.txt
fi
cp assets/MenuBarIcon.png assets/MenuBarIcon@2x.png assets/MenuBarIcon@3x.png $APP/Contents/Resources/
# English base, Thai translation (follows the Mac's language). Compiled from the String Catalog.
[[ -f Localization/MacHost.xcstrings ]] && xcrun xcstringstool compile Localization/MacHost.xcstrings \
  --output-directory $APP/Contents/Resources >/dev/null
for f in $APP/Contents/Resources/*.lproj/MacHost.strings(N); do mv $f ${f:h}/Localizable.strings; done
# Updates: the signed feed, the key its downloads are checked against, a daily look by default.
# SUAllowsAutomaticUpdates off: Sparkle never installs by itself. An install closes Skyhand for a
# moment, which would cut off whoever is connected, so a person picks the moment.
# SUVerifyUpdateBeforeExtraction: a download is checked against the key before its disk image is even
# opened. (Should the key ever be lost, Sparkle falls back to a disk image signed with this app's
# Developer ID team, which scripts/release-mac.sh does: that is the way to bring in a new key.)
# SUEnableSystemProfiling off (Sparkle's default, written down): a check sends nothing about the Mac
# or its owner, only the request for the feed (docs/PRIVACY.md).
# CFBundleAllowMixedLocalizations lets Sparkle's windows follow the Mac's language even where Skyhand
# itself has no translation.
UPDATER_KEYS=
[[ -n $UPDATES ]] && UPDATER_KEYS="  <key>SUFeedURL</key><string>${SKYHAND_DOWNLOAD_URL%/}/appcast.xml</string>
  <key>SUPublicEDKey</key><string>$SKYHAND_SPARKLE_PUBLIC_KEY</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAllowsAutomaticUpdates</key><false/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>SUEnableSystemProfiling</key><false/>
  <key>CFBundleAllowMixedLocalizations</key><true/>"
cat > $APP/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Skyhand</string>
  <key>CFBundleDisplayName</key><string>Skyhand</string>
  <key>CFBundleExecutable</key><string>Skyhand</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>SkyhandRelayFallback</key><string>$SKYHAND_RELAY_FALLBACK</string>
  <key>SkyhandRelayAddress</key><string>$SKYHAND_RELAY_ADDRESS</string>
  <key>SkyhandRelayPins</key><string>$SKYHAND_RELAY_PINS</string>
  <key>SkyhandPairingGroup</key><string>$PAIRING_GROUP</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>th</string></array>
$UPDATER_KEYS
</dict></plist>
PLIST
plutil -lint -s $APP/Contents/Info.plist
# Hardened runtime: no injected libraries or debugger attach. The root helper only trusts a host
# signed this way (LockTyper.verifyPeer), so other code running as the user can't speak for Skyhand.
RUNTIME=(--options runtime)
[[ $SIGN_IDENTITY == - ]] && RUNTIME=()
[[ -n $PAIRING_GROUP ]] && cp $SKYHAND_MAC_PROFILE $APP/Contents/embedded.provisionprofile
# Sparkle's own programs first, from the inside out, each with the same identity and the hardened
# runtime, in the order Sparkle's documentation gives for signing outside Xcode
# (https://sparkle-project.org/documentation/sandboxing/#code-signing). Never --deep: the downloader
# service keeps its own entitlements, which --deep would stamp on everything else or drop.
if [[ -n $UPDATES ]]; then
  codesign --force $TIMESTAMP $RUNTIME --sign "$SIGN_IDENTITY" $SPARKLE/Versions/B/XPCServices/Installer.xpc
  codesign --force $TIMESTAMP $RUNTIME --preserve-metadata=entitlements --sign "$SIGN_IDENTITY" $SPARKLE/Versions/B/XPCServices/Downloader.xpc
  codesign --force $TIMESTAMP $RUNTIME --sign "$SIGN_IDENTITY" $SPARKLE/Versions/B/Autoupdate
  codesign --force $TIMESTAMP $RUNTIME --sign "$SIGN_IDENTITY" $SPARKLE/Versions/B/Updater.app
  codesign --force $TIMESTAMP $RUNTIME --sign "$SIGN_IDENTITY" $SPARKLE
fi
# The unlock helper travels inside the app, so Settings can install it on a Mac that has no source checkout
# (its installer is part of the program: HelperInstallScript.swift). A separate signature: it runs on its own, as root, outside the app.
mkdir -p $APP/Contents/Helpers
cp $BIN $APP/Contents/Helpers/Skyhand-helper
codesign --force $TIMESTAMP $RUNTIME --sign "$SIGN_IDENTITY" --identifier com.example.skyhand.mac.helper $APP/Contents/Helpers/Skyhand-helper
codesign --force $TIMESTAMP $RUNTIME --entitlements $ENTITLEMENTS --sign "$SIGN_IDENTITY" --identifier $BUNDLE_ID $APP
[[ $ENTITLEMENTS == assets/Host.entitlements ]] || rm -f $ENTITLEMENTS
# macOS kills an app whose entitlements its profile doesn't cover the moment it starts: find out now.
if ! $APP/Contents/MacOS/Skyhand --help >/dev/null 2>&1; then
  echo "The new app does not start (signing or provisioning profile problem). The installed app was left as it is."
  echo "Look at: codesign -d --entitlements - $APP   and   log show --last 1m --predicate 'process == \"amfid\"'"
  exit 1
fi
# Can it keep its paired devices from other programs? Needs the profile (PairingVault.swift).
if [[ -n $PAIRING_GROUP ]]; then
  CHECK=$($APP/Contents/MacOS/Skyhand --pairing-vault-check 2>&1) || true
  if [[ $CHECK != *"pairing vault: on"* ]]; then
    echo "The new app cannot use its Keychain group: $CHECK"
    # A build machine may have no usable Keychain of its own; the signature is the same either way.
    [[ -n ${GITHUB_ACTIONS:-} ]] && echo "::warning::pairing vault not checked on this runner" || exit 1
  fi
fi
# The same for the framework inside. With the hardened runtime macOS loads it only when it carries this
# team's signature, and the weak link would hide a refusal (or a build that never saw the framework)
# until somebody looks for an update. So a build that is meant to update itself must say that it can.
if [[ -n $UPDATES ]]; then
  CHECK=$($APP/Contents/MacOS/Skyhand --updater-check 2>&1) || true
  if [[ $CHECK != *"updates: on"* ]]; then
    echo "The new app was meant to look for updates, but its updater does not work:"; echo "$CHECK"; exit 1
  fi
fi
if [[ -n $PACKAGE || -n $BUILD_ONLY ]]; then
  rm -rf $FINAL_APP
  mv $APP $FINAL_APP
  rm -rf $STAGE
  DONE=Built; [[ -n $PACKAGE ]] && DONE=Packaged
  FEED=off; [[ -n $UPDATES ]] && FEED="on, feed ${SKYHAND_DOWNLOAD_URL%/}/appcast.xml"
  echo "$DONE $FINAL_APP (version $VERSION build $BUILD, signed: $SIGN_IDENTITY, updates: $FEED)"
  if [[ -z $UPDATES && -n $PACKAGE ]]; then
    WHY="No SKYHAND_SPARKLE_PUBLIC_KEY or no SKYHAND_DOWNLOAD_URL"; [[ -z ${SKYHAND_NO_UPDATER:-} ]] || WHY="SKYHAND_NO_UPDATER is set"
    echo "$WHY: this app will NOT update itself."
  fi
  exit 0
fi
# Stop the running copy and put the new one in its place (launchd restarts it below if the agent is installed).
launchctl bootout gui/$(id -u)/$BUNDLE_ID 2>/dev/null || true
launchctl bootout gui/$(id -u)/$OLD_LABEL 2>/dev/null || true
# Not the "--mcp" copies: those belong to agent sessions that are running now, and keep working.
# Not the agent daemon either: it holds the runs started from the iPhone (the new app replaces it
# once it is idle).
for pid in $(pgrep -x Skyhand || true) $(pgrep -x MacRemoteHost || true); do
  ps -o args= -p $pid | grep -q -E -- '--mcp|--agent-daemon' || kill $pid 2>/dev/null || true
done
WAS_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" $FINAL_APP/Contents/Info.plist 2>/dev/null || true)
rm -rf $FINAL_APP
mv $APP $FINAL_APP
rm -rf $STAGE
APP=$FINAL_APP
echo "Built $APP (signed: $SIGN_IDENTITY${PAIRING_GROUP:+, iCloud pairing group $PAIRING_GROUP})"
# Stand-alone copy for the root unlock helper (scripts/install-helper.sh). It can't be copied out of
# the .app: the bundle signature covers Info.plist, so a lone copy fails to launch (OS_REASON_EXEC).
HELPER=$DEST/Skyhand-helper
cp $APP/Contents/Helpers/Skyhand-helper $HELPER
AGENTS=$HOME/Library/LaunchAgents
if [[ -n $LOGIN_AGENT || -f $AGENTS/$BUNDLE_ID.plist || -f $AGENTS/$OLD_LABEL.plist ]]; then
  # Writes the agent for this copy, takes out one left under the old name, and starts it.
  $APP/Contents/MacOS/Skyhand --install-agent
else
  echo "Start it:  open $APP     (menu bar icon)     — or —     scripts/make-app.sh --login-agent"
fi
if [[ -n $WAS_ID && $WAS_ID != $BUNDLE_ID ]]; then
  echo
  echo "The app's id changed ($WAS_ID → $BUNDLE_ID), so macOS treats it as a new app. Once, at this Mac:"
  echo "  1. System Settings › Privacy & Security › Screen Recording and Accessibility: turn on Skyhand"
  echo "     (the Skyhand menu › Permissions… walks through it)."
  echo "  2. Skyhand › Settings › Unlock › Install helper again (administrator password)."
fi
