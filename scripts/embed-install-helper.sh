#!/bin/zsh
# Writes scripts/install-helper.sh into Sources/SkyhandHost/HelperInstallScript.swift, so that the app runs it from
# its own signed program and not from a file. Run it after every change of the script; HelperInstallerTests checks.
set -euo pipefail
cd "${0:A:h}/.."
SCRIPT=$(<scripts/install-helper.sh)
[[ $SCRIPT != *'"""##'* ]] || { echo 'the script must not contain """##'; exit 1 }
{
  print -r -- '// Made from scripts/install-helper.sh by scripts/embed-install-helper.sh. Do not edit.'
  print -r -- 'enum HelperInstallScript {'
  print -r -- '    static let text = ##"""'
  print -r -- "$SCRIPT"
  print -r -- '"""##'
  print -r -- '}'
} > Sources/SkyhandHost/HelperInstallScript.swift
