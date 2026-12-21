#!/bin/bash
# Checks the Touch ID / Face ID modules before install-pam.sh installs them as root (CL-007).
#
# usage: verify-auth-modules.sh <staged-dir> (--app <WiredDisplayHost.app> | --team <TEAMID> | --allow-adhoc)
#
# <staged-dir> holds pam_wireddisplay.so and WiredDisplayAuth.bundle, already copied somewhere
# only root can write, so nothing can swap them between this check and the install.
#   --app    the modules came with this app: the app's own signature must be valid, and the
#            modules must be signed by the same team (the release and the owner's builds).
#   --team   the modules must be signed by this team.
#   --allow-adhoc  modules root just built from source on this Mac; a valid signature is
#            still required, but no team.
# Prints the team on success. Exit 0 when the modules may be installed, 1 when not, 2 on bad usage.
set -euo pipefail

DIR="${1:-}"
MODE="${2:-}"
ARG="${3:-}"
if [[ -z "$DIR" || ! -d "$DIR" ]]; then
  echo "usage: verify-auth-modules.sh <staged-dir> (--app APP | --team TEAMID | --allow-adhoc)" >&2
  exit 2
fi
SO="$DIR/pam_wireddisplay.so"
BUNDLE="$DIR/WiredDisplayAuth.bundle"

team_of() {
  # codesign prints "TeamIdentifier=not set" for ad-hoc signatures.
  codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p' | head -1
}

fail() { echo "error: $*; the Touch ID / Face ID modules were not installed." >&2; exit 1; }

for item in "$SO" "$BUNDLE"; do
  [[ -e "$item" && ! -L "$item" ]] || fail "missing or linked module $(basename "$item")"
  codesign --verify --strict --deep "$item" 2>/dev/null || fail "$(basename "$item") has no valid code signature"
done
if [[ "$(file -b "$SO")" != *"Mach-O"* ]]; then
  fail "pam_wireddisplay.so is not a Mach-O library"
fi

SO_TEAM="$(team_of "$SO")"
BUNDLE_TEAM="$(team_of "$BUNDLE")"
[[ "$SO_TEAM" == "$BUNDLE_TEAM" ]] || fail "the two modules are signed by different teams"

case "$MODE" in
  --app)
    [[ -n "$ARG" && -d "$ARG" ]] || { echo "usage: --app needs the app bundle" >&2; exit 2; }
    codesign --verify --strict "$ARG" 2>/dev/null || fail "the app that carries the modules has no valid code signature"
    EXPECTED="$(team_of "$ARG")"
    [[ -n "$EXPECTED" && "$EXPECTED" != "not set" ]] || fail "the app is not signed by a team"
    ;;
  --team)
    [[ "$ARG" =~ ^[A-Z0-9]{10}$ ]] || { echo "usage: --team needs a 10-character team ID" >&2; exit 2; }
    EXPECTED="$ARG"
    ;;
  --allow-adhoc)
    echo "${SO_TEAM:-not set}"
    exit 0
    ;;
  *)
    echo "usage: verify-auth-modules.sh <staged-dir> (--app APP | --team TEAMID | --allow-adhoc)" >&2
    exit 2
    ;;
esac

[[ "$SO_TEAM" != "not set" && -n "$SO_TEAM" ]] || fail "the modules are not signed by a team"
[[ "$SO_TEAM" == "$EXPECTED" ]] || fail "the modules are signed by another team than expected"
echo "$SO_TEAM"
