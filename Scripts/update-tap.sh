#!/usr/bin/env bash
# update-tap.sh — Point the Homebrew tap at a published release.
#
# The tap (OpenEmu-Silicon/homebrew-openemu-silicon) holds only Casks/openemu-silicon.rb. Run this AFTER the GitHub
# Release is published, because the cask downloads the published DMG. It downloads that DMG, checks it matches the
# appcast, and commits the new version and SHA-256 to the tap's main branch. Uses your local `gh` login; no secret.
#
# Usage: ./Scripts/update-tap.sh <version>      # e.g. 1.5.0
set -euo pipefail
REPO="OpenEmu-Silicon/OpenEmu-Silicon"
TAP="OpenEmu-Silicon/homebrew-openemu-silicon"
VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Usage: $0 <version> (X.Y.Z)" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'case "$WORK" in /tmp/*|/var/folders/*|/private/*) rm -rf "$WORK";; esac' EXIT

echo "Downloading the published v$VERSION DMG..."
curl -fsSL -o "$WORK/OpenEmu-Silicon.dmg" "https://github.com/$REPO/releases/download/v$VERSION/OpenEmu-Silicon.dmg" \
  || { echo "ERROR: v$VERSION is not published yet (the DMG does not download). Publish the release first." >&2; exit 1; }
SHA="$(shasum -a 256 "$WORK/OpenEmu-Silicon.dmg" | awk '{print $1}')"

# The appcast must advertise this exact file, or Sparkle and the cask would disagree.
LEN="$(stat -f %z "$WORK/OpenEmu-Silicon.dmg")"
curl -fsSL "https://raw.githubusercontent.com/$REPO/main/appcast.xml" > "$WORK/appcast.xml"
grep -q "sparkle:shortVersionString=\"$VERSION\"" "$WORK/appcast.xml" \
  || { echo "ERROR: the live appcast.xml does not list $VERSION yet. Merge the release PR first." >&2; exit 1; }
grep -q "length=\"$LEN\"" "$WORK/appcast.xml" \
  || { echo "ERROR: the DMG size ($LEN) does not match the appcast length. Something is out of sync." >&2; exit 1; }

gh repo clone "$TAP" "$WORK/tap" -- --depth 1 -q
CASK="$WORK/tap/Casks/openemu-silicon.rb"
sed -i '' "s/^  version \"[^\"]*\"/  version \"$VERSION\"/" "$CASK"
sed -i '' "s/^  sha256 \"[^\"]*\"/  sha256 \"$SHA\"/" "$CASK"
if git -C "$WORK/tap" diff --quiet; then echo "The tap already has $VERSION."; exit 0; fi
git -C "$WORK/tap" commit -q -am "openemu-silicon $VERSION"
git -C "$WORK/tap" push -q origin HEAD:main
echo "Tap updated: openemu-silicon $VERSION (sha256 $SHA)"
