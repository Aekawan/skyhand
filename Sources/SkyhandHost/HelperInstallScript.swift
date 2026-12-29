// Made from scripts/install-helper.sh by scripts/embed-install-helper.sh. Do not edit.
enum HelperInstallScript {
    static let text = ##"""
#!/bin/zsh -f
# Installs the Skyhand unlock helper (root LaunchDaemon). Run it yourself:
#   sudo /bin/zsh -f scripts/install-helper.sh [--team TEAMID]
#   sudo /bin/zsh -f scripts/install-helper.sh --uninstall
#   /bin/zsh -f scripts/install-helper.sh --check [--helper FILE] [--team TEAMID]    only looks; needs no root
# (-f: without it zsh reads .zshenv from your home folder first, as root.)
#
#   --helper FILE   the helper to install (default: the one scripts/make-app.sh leaves in ~/Applications)
#   --team TEAMID   install it only if this developer team signed it. Without it you are asked.
#   --user NAME     the account whose Mac it unlocks (default: whoever ran sudo)
#
# The helper is a root-owned copy of SkyhandHost in /Library/PrivilegedHelperTools, so nothing the user
# account can write ever runs as root. It only serves already-paired phones, on port 7421.
#
# Skyhand's Settings runs this same text, but from inside its own signed program (HelperInstallScript.swift), never
# from a file: a file in the app could be changed by other programs before root reads it. After a change here run
# scripts/embed-install-helper.sh. Keep it plain ASCII.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
LABEL=com.example.skyhand.mac.helper
BIN=/Library/PrivilegedHelperTools/$LABEL
PLIST=/Library/LaunchDaemons/$LABEL.plist
LOG=/Library/Logs/Skyhand-helper.log

fail() { echo "$1"; exit 1; }
ACTION=install SRC= TEAM= USER_NAME=
while (( $# )); do
  case $1 in
    --uninstall) ACTION=uninstall ;;
    --check) ACTION=check ;;
    --helper) SRC=${2:?--helper needs a file}; shift ;;
    --team) TEAM=${2:?--team needs a team id}; shift ;;
    --user) USER_NAME=${2:?--user needs a name}; shift ;;
    *) fail "unknown option: $1" ;;
  esac
  shift
done
[[ -z $TEAM || $TEAM =~ '^[A-Z0-9]{10}$' ]] || fail "not a team id: $TEAM"
[[ $ACTION == check || $EUID -eq 0 ]] || fail "run with sudo: sudo /bin/zsh -f scripts/install-helper.sh"

# The helper's name before the rename: removed whenever this one is installed or removed.
OLD_LABEL=local.macremote.helper
remove_old() {
  launchctl bootout system/$OLD_LABEL 2>/dev/null || true
  rm -f /Library/LaunchDaemons/$OLD_LABEL.plist /Library/PrivilegedHelperTools/$OLD_LABEL
}

if [[ $ACTION == uninstall ]]; then
  launchctl bootout system/$LABEL 2>/dev/null || true
  rm -f "$PLIST" "$BIN"
  # The helper's own copy of the paired devices (public keys).
  rm -f "/Library/Application Support/Skyhand/"paired-*.json(N)
  remove_old
  echo "Skyhand unlock helper removed"
  exit 0
fi

[[ -n $USER_NAME ]] || USER_NAME=${SUDO_USER:-$(stat -f %Su /dev/console)}
[[ $USER_NAME =~ '^[A-Za-z0-9_][A-Za-z0-9._-]*$' && $USER_NAME != root ]] || fail "not a user's account: $USER_NAME"
USER_HOME=$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: //p')
[[ $USER_HOME == /* && $USER_HOME != *[\<\>\&]* ]] || fail "no home folder for $USER_NAME"
[[ -n $SRC ]] || SRC="$USER_HOME/Applications/Skyhand-helper"
STATE="$USER_HOME/Library/Application Support/Skyhand"
# A Mac set up before the rename keeps its state in "MacRemote" (see HostState.defaultDirectory).
[[ -d "$STATE" || ! -d "$USER_HOME/Library/Application Support/MacRemote" ]] || STATE="$USER_HOME/Library/Application Support/MacRemote"
[[ -f "$SRC" && ! -L "$SRC" ]] || fail "not found: $SRC - run scripts/make-app.sh first"

# Copy first, then check the copy: once it is root's, the user-writable original can't be swapped after the check.
if [[ $ACTION == check ]]; then
  TMP=$(mktemp -t skyhand-helper)
  trap 'rm -f "$TMP"' EXIT
  cp "$SRC" "$TMP"
else
  [[ -f "$STATE/host-key" ]] || fail "no host key in $STATE - start Skyhand once first"
  mkdir -p /Library/PrivilegedHelperTools
  TMP=$(mktemp /Library/PrivilegedHelperTools/.skyhand-helper.XXXXXX)
  trap 'rm -f "$TMP"' EXIT
  install -o root -g wheel -m 700 "$SRC" "$TMP"
fi

team_of() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
NEW_TEAM=$(team_of "$TMP")
[[ $NEW_TEAM =~ '^[A-Z0-9]{10}$' ]] || fail "the helper must be signed with an Apple-issued certificate"
[[ -z $TEAM || $TEAM == $NEW_TEAM ]] || fail "refusing: the helper is signed by team $NEW_TEAM, not $TEAM"
codesign --verify --strict -R="anchor apple generic and identifier \"$LABEL\" and certificate leaf[subject.OU] = \"$NEW_TEAM\"" "$TMP" \
  || fail "signature check failed: this is not the Skyhand helper, or it was changed"
# Read the whole output first: with pipefail, grep -q closing the pipe early fails codesign (SIGPIPE).
SIG_INFO=$(codesign -dv "$TMP" 2>&1)
[[ $SIG_INFO == *flags=*runtime* ]] || fail "the helper must be signed with the hardened runtime (scripts/make-app.sh)"
# Reinstall: only the same developer may replace an installed helper.
OLD_TEAM=
[[ ! -f $BIN ]] || OLD_TEAM=$(team_of "$BIN" || true)
if [[ $OLD_TEAM =~ '^[A-Z0-9]{10}$' && $OLD_TEAM != $NEW_TEAM ]]; then
  echo "the installed helper is signed by team $OLD_TEAM, this one by $NEW_TEAM"
  fail "refusing: remove the installed one first (--uninstall)"
fi
if [[ $ACTION == check ]]; then
  echo "helper signed by team $NEW_TEAM"
  exit 0
fi
# The first helper on this Mac, and nobody said whose it should be: a person has to.
if [[ -z $TEAM && $OLD_TEAM != $NEW_TEAM ]]; then
  [[ -t 0 ]] || fail "refusing: say which developer team may sign the helper (--team)"
  read -r "ANSWER?The helper is signed by developer team $NEW_TEAM. Is that yours or Skyhand's? Install it as root? [y/N] "
  [[ $ANSWER == [yY]* ]] || fail "not installed"
fi
echo "helper signed by team $NEW_TEAM"

launchctl bootout system/$LABEL 2>/dev/null || true
remove_old
chmod 755 "$TMP"
mv -f "$TMP" "$BIN"
trap - EXIT

rm -f "$PLIST"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN</string>
    <string>--unlock-helper</string>
    <string>--state-dir</string>
    <string>$STATE</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>5</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PL
chown root:wheel "$PLIST"; chmod 644 "$PLIST"
launchctl bootstrap system "$PLIST"
sleep 1
launchctl print system/$LABEL | grep -E "state =|pid =" || true
tail -3 "$LOG" 2>/dev/null || true
echo "Skyhand unlock helper installed (log: $LOG)"
"""##
}
