#!/usr/bin/env bash
#
# import-exercise-media.sh — turn purchased GymVisual GIFs into bundled looping clips.
#
# Workflow:
#   1. Buy the animated GIFs from GymVisual (see scripts/exercise-media/shopping_list.csv).
#   2. Save each GIF into ./_incoming/ named <exerciseID>.gif  (e.g. bb_bench.gif).
#      The id column in the shopping list IS the filename to use.
#   3. Run this script from the repo root:  ./scripts/import-exercise-media.sh
#
# It transcodes every _incoming/<id>.gif to a compact, muted, loop-friendly H.264 MP4 plus a
# poster JPEG, writing both into Werk/ExerciseMedia/<id>.{mp4,jpg}. That folder is bundled as an
# Xcode folder reference (see project.yml), so the new files ship with no project edits — the app's
# ExerciseMedia resolver keys straight off <exerciseID>.
#
# Requires ffmpeg:  brew install ffmpeg
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IN="$ROOT/_incoming"
OUT="$ROOT/Werk/ExerciseMedia"
CATALOG="$ROOT/Werk/AI/ExerciseLibrary.json"
MAXSIDE="${MAXSIDE:-480}"   # longest side, px (override: MAXSIDE=640 ./scripts/import-exercise-media.sh)

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "error: ffmpeg not found. Install it with:  brew install ffmpeg" >&2
  exit 1
fi
mkdir -p "$OUT"

# Valid catalog ids (so a typo'd filename is caught, not silently shipped).
VALID_IDS="$(python3 -c "import json,sys; print('\n'.join(e['id'] for e in json.load(open('$CATALOG'))))")"
is_valid() { grep -qxF "$1" <<<"$VALID_IDS"; }

shopt -s nullglob
sources=("$IN"/*.gif "$IN"/*.mov "$IN"/*.mp4 "$IN"/*.webp)
if [ ${#sources[@]} -eq 0 ]; then
  echo "No source files in $IN — save your purchased GIFs there as <exerciseID>.gif first."
  exit 0
fi

imported=0; skipped=0
for src in "${sources[@]}"; do
  id="$(basename "$src")"; id="${id%.*}"
  if ! is_valid "$id"; then
    echo "  ⚠ skip '$(basename "$src")' — '$id' is not a catalog exercise id (check the shopping-list id column)"
    skipped=$((skipped+1)); continue
  fi
  # Cap the longer side at MAXSIDE without upscaling; -2 keeps aspect + even dimensions (H.264 needs even).
  scale="scale='if(gt(iw,ih),min(iw,$MAXSIDE),-2)':'if(gt(iw,ih),-2,min(ih,$MAXSIDE))'"
  ffmpeg -y -loglevel error -i "$src" \
    -vf "$scale,format=yuv420p" -an \
    -c:v libx264 -profile:v high -crf 23 -preset veryslow -movflags +faststart \
    "$OUT/$id.mp4"
  # Poster = first frame, same scaling, for the on-card/static fallback.
  ffmpeg -y -loglevel error -i "$src" -vf "$scale" -frames:v 1 "$OUT/$id.jpg"
  echo "  ✓ $id"
  imported=$((imported+1))
done

echo ""
echo "Imported $imported clip(s) into Werk/ExerciseMedia/ (skipped $skipped)."

# Report catalog exercises still without a clip, so coverage gaps are visible.
missing="$(comm -23 <(sort <<<"$VALID_IDS") <(cd "$OUT" && ls *.mp4 2>/dev/null | sed 's/\.mp4$//' | sort) || true)"
if [ -n "$missing" ]; then
  n="$(wc -l <<<"$missing" | tr -d ' ')"
  echo ""
  echo "Still missing a clip ($n of 67) — the app shows no 'How to perform' for these until added:"
  sed 's/^/  · /' <<<"$missing"
fi
