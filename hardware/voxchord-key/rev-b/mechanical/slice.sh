#!/bin/bash
set -eu
cd "$(dirname "$0")"
out=${1:?Pass a temporary output directory}
mkdir -p "$out"
slicer=${PRUSASLICER:-prusa-slicer}
for f in stl/*.stl stl-fdm/*.stl straight/stl/*.stl reinforced/stl/*.stl; do
  name=${f%.stl}
  dst="$out/${name//\//-}"
  supports=(--support-material --support-material-buildplate-only)
  # The inverted lid is self-supporting apart from the short duct bridges.
  # Even bed-only supports can grow through the grille and plug its bores.
  if [[ $f == */lid.stl ]]; then supports=(--no-support-material); fi
  "$slicer" --export-gcode --nozzle-diameter 0.4 --layer-height 0.12 \
    --first-layer-height 0.2 --perimeters 3 "${supports[@]}" \
    --brim-width 3 \
    --output "$dst.gcode" "$f" > "$dst.log" 2>&1
  grep -q '^;TYPE:External perimeter' "$dst.gcode"
  printf '%s FFF %s' "$f" "$(grep -c '^;LAYER_CHANGE' "$dst.gcode")"
  if [[ $f == stl/* || $f == straight/stl/* || $f == reinforced/stl/* ]]; then
    # Tilt both straight variants on the resin supports. In particular, the
    # large flat lid at 0° can abort 2.9.8 during support-point generation.
    tilt=0
    if [[ $f == straight/stl/* || $f == reinforced/stl/* ]]; then tilt=15; fi
    "$slicer" --export-sla --rotate-x "$tilt" --layer-height 0.05 --initial-layer-height 0.05 \
      --supports-enable --support-buildplate-only \
      --output "$dst.sl1" "$f" > "$dst-sla.log" 2>&1
    unzip -tq "$dst.sl1" > /dev/null
    layers=$(unzip -Z1 "$dst.sl1" | grep -c '[0-9]\.png$')
    test "$layers" -gt 0
    printf ' SLA %s' "$layers"
  fi
  printf '\n'
done
