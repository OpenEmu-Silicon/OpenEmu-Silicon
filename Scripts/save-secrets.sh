#!/usr/bin/env bash
# save-secrets.sh — Save this checkout's real credential files into the secrets home, once.
#
# Every new worktree (and release.sh) fills its credential files from the secrets home, so the real values live in one
# place outside any checkout and survive deleting a worktree. Run it from a checkout whose
# OpenEmu/ScreenScraperDevCredentials.swift and OpenEmu/CheatWorksSecrets.swift hold your real values. It never prints
# them, and refuses to save a file that still holds the template placeholders.
#
# Usage: ./Scripts/save-secrets.sh
# The folder is ~/.openemu-secrets, or $OE_SECRETS_HOME. Keep a backup of it in your password manager.

set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

HOME_DIR="$(harness_secrets_home)"
mkdir -p "$HOME_DIR" && chmod 700 "$HOME_DIR"
saved=0
for f in ScreenScraperDevCredentials CheatWorksSecrets; do
  src="$REPO_ROOT/OpenEmu/$f.swift"
  marker=$(harness_placeholder_marker "$f")
  if [ ! -f "$src" ]; then echo "skip  $f.swift: not in this checkout"
  elif grep -q "$marker" "$src"; then echo "skip  $f.swift: still holds the placeholders here, not saved"
  else
    dst="$HOME_DIR/$f.swift"
    # Keep the previous saved copy if this checkout's differs, so a stale checkout cannot silently replace a newer value.
    if [ -f "$dst" ] && ! cmp -s "$src" "$dst"; then cp "$dst" "$dst.previous" && chmod 600 "$dst.previous" && echo "note  $f.swift: the saved copy differed; kept it as $f.swift.previous"; fi
    if cp "$src" "$dst" && chmod 600 "$dst"; then echo "saved $f.swift -> $HOME_DIR"; saved=$((saved + 1)); else echo "FAIL  could not save $f.swift to $HOME_DIR" >&2; fi
  fi
done
[ "$saved" -gt 0 ] || { echo "Nothing saved. Run this from a checkout that has the real files." >&2; exit 1; }
echo "Done. Back this folder up in your password manager. New worktrees and release.sh now fill from it."
