#!/usr/bin/env bash
# Bakes every built-in sticker's vectors for the in-game paint plotter.
#
#   tools/plotter/bake_sticker_vectors.sh /path/to/godot
#
# Writes resources/plotter/sticker_vectors.bin. Runs in a bare throwaway
# project, so none of the game's autoloads start.
set -euo pipefail
GODOT="$1"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/scripts" "$TMP/tools"
cp -R "$REPO/scripts/plotter" "$TMP/scripts/"
cp -R "$REPO/tools/plotter" "$TMP/tools/"
printf 'config_version=5\n\n[application]\nconfig/name="bake-sticker-vectors"\n' > "$TMP/project.godot"
"$GODOT" --headless --editor --quit-after 100 --path "$TMP" >/dev/null 2>&1 || true
STICKER_REPO="$REPO" "$GODOT" --headless --path "$TMP" -s res://tools/plotter/bake_sticker_vectors.gd -- "$REPO/resources/plotter/sticker_vectors.bin"
