#!/usr/bin/env bash
# Create a disposable workspace of synthetic files for MANUAL testing of FileGuard.
# Usage: scripts/create-test-workspace.sh [path] [--reset]
# Default path: ~/FileGuardTestWorkspace. Never points at Desktop/Documents/Downloads.
# --reset deletes the workspace first, but ONLY if it carries our marker file.
set -euo pipefail
TARGET="${HOME}/FileGuardTestWorkspace"; RESET=0
for a in "$@"; do case "$a" in --reset) RESET=1 ;; *) TARGET="$a" ;; esac; done
MARKER=".fileguard-test-workspace"

case "$(cd "$(dirname "$TARGET")" 2>/dev/null && pwd)/$(basename "$TARGET")" in
  "$HOME"|"$HOME/Desktop"|"$HOME/Documents"|"$HOME/Downloads"|/) echo "Refusing to use $TARGET"; exit 2 ;;
esac

if [[ -e "$TARGET" ]]; then
  if [[ ! -f "$TARGET/$MARKER" ]]; then echo "Refusing: $TARGET exists and is not a FileGuard test workspace"; exit 2; fi
  if [[ $RESET -eq 1 ]]; then rm -rf "$TARGET"; else echo "Exists: $TARGET (use --reset to recreate)"; exit 0; fi
fi

mkdir -p "$TARGET"
echo "Synthetic FileGuard test workspace. Safe to delete." > "$TARGET/$MARKER"
cd "$TARGET"
mkdir -p Desktop Documents/College Projects/demo-app/src Photos "Unicode Names"
printf '%%PDF-1.4 synthetic\n' > Desktop/Assignment.pdf
echo "# Notes" > Documents/notes.md
echo "# Demo app" > Projects/demo-app/README.md
echo 'print("hello")' > Projects/demo-app/src/main.swift
for i in $(seq -w 0 49); do printf 'img%s' "$i" > "Photos/IMG_00$i.jpg"; done
echo x > "Unicode Names/Résumé.txt"; echo x > "Unicode Names/日本語 ファイル 📄.txt"
echo "Created $TARGET ($(find . -type f | wc -l | tr -d ' ') files)"
