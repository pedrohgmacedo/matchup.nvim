#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${1:-https://github.com/andymass/vim-matchup.git}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

git clone --depth 1 --filter=blob:none --sparse "$REPO_URL" "$TMP_DIR/vim-matchup"
git -C "$TMP_DIR/vim-matchup" sparse-checkout set after/queries

REV="$(git -C "$TMP_DIR/vim-matchup" rev-parse HEAD)"
rm -rf "$ROOT_DIR/queries"
cp -a "$TMP_DIR/vim-matchup/after/queries" "$ROOT_DIR/queries"
printf '%s\n' "$REV" > "$ROOT_DIR/queries/.upstream-rev"

echo "Synced queries/*/matchup.scm from $REPO_URL @ $REV"
