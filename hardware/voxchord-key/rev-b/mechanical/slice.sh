#!/bin/bash
set -eu
cd "$(dirname "$0")"
out=${1:?Pass a temporary output directory}
mkdir -p "$out"
for f in stl/*.stl stl-fdm/*.stl; do
  name=${f%.stl}
  dst="$out/${name//\//-}"
  "${PRUSASLICER:-prusa-slicer}" --export-gcode --nozzle-diameter 0.4 --layer-height 0.12 --first-layer-height 0.2 --perimeters 3 --support-material --brim-width 3 --output "$dst.gcode" "$f" > "$dst.log" 2>&1
  test -s "$dst.gcode"
  printf '%s ' "$f"
  grep -c '^;LAYER_CHANGE' "$dst.gcode"
done
