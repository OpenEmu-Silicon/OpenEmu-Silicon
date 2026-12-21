#!/usr/bin/env bash
# Prepare the FBNeo (FinalBurn Neo) source used by FBNeo/FBNeo.xcodeproj.
#
# This checks out a pinned revision of upstream finalburnneo/FBNeo, which carries
# the headless burner interface (src/burner/headless/). Unlike the MAME core there
# is no local patch file: OpenEmu-specific changes go upstream as pull requests,
# so updating means bumping the revision below to a newer upstream commit.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
FBNEO_DIR="$REPO_ROOT/FBNeo"
DEPS_DIR="$FBNEO_DIR/deps"
SRC_DIR="$DEPS_DIR/fbneo"
REMOTE="https://github.com/finalburnneo/FBNeo.git"
BRANCH="master"
# Keep in sync with FBNeo/deps-fbneo-revision.txt.
REVISION="77a1f547dfbecd9ab2d3fdf2c53304ff20171a7c"

mkdir -p "$DEPS_DIR"

if [ ! -e "$SRC_DIR/.git" ]; then
  echo "Cloning finalburnneo/FBNeo into $SRC_DIR..."
  git clone --no-tags --branch "$BRANCH" "$REMOTE" "$SRC_DIR"
fi

cd "$SRC_DIR"

# Existing checkouts may point origin at a fork (older pins used the
# OpenEmu-Silicon/fbneo fork); repoint before fetching so the pinned revision
# resolves against upstream.
git remote set-url origin "$REMOTE"

git fetch --no-tags origin "$REVISION"
git checkout --detach "$REVISION"

echo "FBNeo source ready at $SRC_DIR (revision $REVISION)"
