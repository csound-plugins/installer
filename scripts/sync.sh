#!/bin/bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# SITE_DIR="$HOME/dev/forks/csound-plugins.github.io"
SITE_DIR="$HOME/dev/forks/csoundqt.github.io"

cp "$REPO_DIR/getcsound.sh"  "$SITE_DIR/docs"
cp "$REPO_DIR/getcsound.ps1" "$SITE_DIR/docs"

cd "$SITE_DIR"
git add docs/getcsound.*
git commit -m "Update installer"
git push
