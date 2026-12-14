#!/bin/bash
# Prints the next free CHANGELOG ID. Run it right before adding an entry: sessions in parallel collided before.
# It looks at every branch and worktree, not only this one. When the local team board is installed, each run also
# reserves the number it prints, so two agents cannot get the same one.
set -euo pipefail
cd "$(dirname "$0")/.."
pattern='^## CHANGE ID: P1-[0-9]+'
ids() {
  local refs=() ref tree
  while IFS= read -r ref; do refs+=("$ref"); done < <(git for-each-ref --format='%(objectname)' refs/heads refs/remotes)
  [ ${#refs[@]} -eq 0 ] || git grep -hoE "$pattern" "${refs[@]}" -- docs/CHANGELOG.md || true
  while IFS= read -r tree; do
    grep -hoE "$pattern" "$tree/docs/CHANGELOG.md" 2>/dev/null || true
  done < <(git worktree list --porcelain | sed -n 's/^worktree //p')
}
last="$(ids | grep -oE '[0-9]+$' | sort -n | tail -1)"
next=$((10#${last:-0} + 1))
board="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/docs/evidence/team/bin/papan"
if [ -x "$board" ]; then
  if reserved="$("$board" nomor --minimal "$next")"; then
    next="$reserved"
  else
    echo "Warning: the number was not reserved on the team board." >&2
  fi
fi
printf 'P1-%03d\n' "$next"
