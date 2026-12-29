#!/bin/zsh
# Fetches Sparkle, the Mac app's updater, and prints the folder it is in. Nothing else is printed.
#
#   scripts/sparkle-fetch.sh        → <repository>/.build/sparkle/<version>
#
# The folder holds Sparkle.xcframework (the prebuilt framework), bin/ (generate_appcast and Sparkle's
# other command-line tools) and LICENSE. It is the archive Sparkle's authors publish for Swift
# packages, the same one SwiftPM would download for the tag. It is fetched here, and not through a
# dependency in Package.swift, because the iPhone project uses this package too: as a dependency,
# every build of the iPhone app would download Sparkle as well.
#
# The download is a plain public file fetched with curl: no account, no keychain. It is used only when
# its SHA-256 is the one written below; anything else is deleted and the script fails. The folder is
# kept, so a second run downloads nothing.
#
# To move to another Sparkle release, change both lines. The checksum must be the `checksum` in
# Sparkle's own Package.swift at that tag:
#   https://github.com/sparkle-project/Sparkle/blob/<version>/Package.swift
VERSION=2.11.0
SHA256=f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15

set -euo pipefail
cd "${0:A:h}/.."
URL=https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-for-Swift-Package-Manager.zip
ROOT=$PWD/.build/sparkle
DIR=$ROOT/$VERSION
FRAMEWORK=$DIR/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework
# The marker is written last, with the checksum the folder was unpacked from.
if [[ ! -f $DIR/.sha256 || $(<$DIR/.sha256) != $SHA256 || ! -d $FRAMEWORK || ! -x $DIR/bin/generate_appcast ]]; then
  TMP=$ROOT/.fetch.$$
  rm -rf $TMP
  mkdir -p $TMP/out
  trap 'rm -rf $TMP' EXIT
  # -q first: no ~/.curlrc. https only, also after a redirect.
  curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --retry 2 \
    --output $TMP/sparkle.zip $URL >&2 \
    || { echo "sparkle-fetch: could not download $URL" >&2; exit 1 }
  GOT=$(shasum -a 256 $TMP/sparkle.zip | cut -d' ' -f1)
  if [[ $GOT != $SHA256 ]]; then
    rm -f $TMP/sparkle.zip
    echo "sparkle-fetch: the download is not the pinned Sparkle $VERSION." >&2
    echo "  expected sha256 $SHA256" >&2
    echo "  got             $GOT" >&2
    echo "  from $URL. Nothing was kept." >&2
    exit 1
  fi
  ditto -x -k $TMP/sparkle.zip $TMP/out >&2      # ditto keeps the framework's symbolic links
  [[ -d $TMP/out/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework && -x $TMP/out/bin/generate_appcast ]] \
    || { echo "sparkle-fetch: the archive does not hold Sparkle.xcframework and bin/generate_appcast" >&2; exit 1 }
  print -r -- $SHA256 > $TMP/out/.sha256
  rm -rf $DIR
  mv $TMP/out $DIR
fi
print -r -- $DIR
