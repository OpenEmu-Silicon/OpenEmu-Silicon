#!/usr/bin/env bash
# release-doctor.sh — Check this Mac has everything a release needs, and report every gap at once.
# Read-only: it builds, uploads and publishes nothing, and never prints a credential, token or key.
#
# Usage: ./Scripts/release-doctor.sh        # exit code is the number of problems found
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

PROBLEMS=0
ok()   { echo "ok    $*"; }
bad()  { echo "FAIL  $*"; PROBLEMS=$((PROBLEMS + 1)); }
warn() { echo "warn  $*"; }

# GitHub
if gh auth status &>/dev/null; then ok "gh is logged in"; else bad "gh is not logged in (fix: gh auth login)"; fi

# Signing and notarization
if security find-identity -v | grep -q "Developer ID Application"; then ok "Developer ID Application certificate"
else bad "no Developer ID Application certificate in the keychain"; fi
if xcrun notarytool history --keychain-profile OpenEmu &>/dev/null; then ok "notarytool profile 'OpenEmu'"
else bad "no notarytool profile (fix: xcrun notarytool store-credentials OpenEmu --apple-id <id> --team-id AJC82Q6789 --password <app-specific-password>)"; fi

# Real credentials
holders=$(harness_placeholder_credentials "$REPO_ROOT" | tr '\n' ' ')
if [ -z "$holders" ]; then ok "ScreenScraper and CheatWorks files hold real values"
else bad "placeholders in: $holders (fix: Scripts/save-secrets.sh from a checkout that has the real files, or copy them into OpenEmu/)"; fi

# Sparkle key: the public key it derives must be the one the app trusts
GK=$(find ~/Library/Developer/Xcode/DerivedData "$HOME/Builds" -path "*/Sparkle/bin/generate_keys" 2>/dev/null | head -1)
APP_KEY=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' OpenEmu/OpenEmu-Info.plist 2>/dev/null)
DERIVED=""; [ -n "$GK" ] && DERIVED=$("$GK" -p 2>/dev/null)
if [ -z "$GK" ]; then warn "Sparkle generate_keys not found (build the project once so the package resolves)"
elif [ -n "$APP_KEY" ] && [ -n "$DERIVED" ] && [ "$DERIVED" = "$APP_KEY" ]; then ok "Sparkle signing key matches the app's SUPublicEDKey"
else bad "Sparkle signing key is missing or does not match SUPublicEDKey (the private key lives in the login keychain, service https://sparkle-project.org, account ed25519)"; fi

# Sentry: needs project:write and project:releases, and a default org and project
if ! command -v sentry-cli &>/dev/null; then bad "sentry-cli is not installed (fix: brew install getsentry/tools/sentry-cli)"
else
  info=$(sentry-cli info 2>&1)
  if ! echo "$info" | grep -q "Method:"; then bad "sentry-cli is not logged in (fix: sentry-cli login)"
  else
    before=$PROBLEMS
    for scope in project:write project:releases; do
      echo "$info" | grep -q -- "- $scope\$" || bad "Sentry token lacks the $scope scope (fix: a new token with project:write, project:releases, org:read; a CI token with only org:ci fails the symbol upload with a 403)"
    done
    echo "$info" | grep -q "Default Organization: -" && bad "no default Sentry org (fix: org= under [defaults] in ~/.sentryclirc)"
    echo "$info" | grep -q "Default Project: -" && bad "no default Sentry project (fix: project= under [defaults] in ~/.sentryclirc)"
    [ "$PROBLEMS" -eq "$before" ] && ok "sentry-cli is logged in with the right scopes, org and project"
  fi
fi

# Python bin on PATH (notarize.sh needs a tool installed there)
case ":$PATH:" in *":$HOME/Library/Python/3.9/bin:"*) ok "PATH includes ~/Library/Python/3.9/bin";; *) warn "PATH lacks ~/Library/Python/3.9/bin; release.sh needs it (PATH=\"\$HOME/Library/Python/3.9/bin:\$PATH\")";; esac

# Disk space: an archive plus core builds need tens of GB
free_gb=$(df -g "$HOME" | awk 'NR==2 {print $4}')
if [ "${free_gb:-0}" -ge 30 ]; then ok "free disk space: ${free_gb} GB"; else bad "only ${free_gb:-?} GB free; a release needs about 30 GB (delete old folders under ~/Builds/openemu)"; fi

# Branch and version
BR=$(git rev-parse --abbrev-ref HEAD)
if [ "$BR" = "main" ] || [[ "$BR" == chore/release-v* ]]; then ok "on branch $BR"; else bad "release.sh must run from main or chore/release-vX.Y.Z (on $BR)"; fi
git fetch -q origin 2>/dev/null && { [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || warn "HEAD is not origin/main"; }
cur=$(grep -o 'sparkle:version="[0-9]*"' appcast.xml | grep -o '[0-9]*' | sort -n | tail -1)
plist=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' OpenEmu/OpenEmu-Info.plist 2>/dev/null)
echo "info  appcast build $cur, plist build $plist (release.sh sets the plist to $((cur + 1)))"

echo
if [ "$PROBLEMS" -eq 0 ]; then echo "Ready: nothing in the way of a release."; else echo "$PROBLEMS problem(s) above."; fi
exit "$PROBLEMS"
