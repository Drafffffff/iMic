#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
cli=${KICAD_CLI:-kicad-cli}
out=fabrication
mkdir -p "$out/reports"
if [[ ${1:-} == --generate ]]; then
  python3 generate.py
  python3 panel.py
  for name in Key-B Panel; do
    "${KICAD_PYTHON:-python3}" fill.py "$name.kicad_pcb"
  done
fi
"$cli" sch erc --exit-code-violations -o "$out/reports/ERC.txt" Key-B.kicad_sch
"$cli" sch export pdf -o "$out/schematic.pdf" Key-B.kicad_sch
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$cli" sch export netlist --format kicadxml -o "$work/nets.xml" Key-B.kicad_sch
for name in Key-B Panel; do
  args=()
  if [[ $name == Key-B ]]; then args+=(--schematic-parity); fi
  "$cli" pcb drc ${args[@]+"${args[@]}"} --exit-code-violations -o "$out/reports/$name-DRC.txt" "$name.kicad_pcb"
  mkdir -p "$work/$name"
  "$cli" pcb export gerbers --layers F.Cu,B.Cu,F.Mask,B.Mask,F.Paste,F.Silkscreen,Edge.Cuts -o "$work/$name/" "$name.kicad_pcb"
  "$cli" pcb export drill --excellon-separate-th -o "$work/$name/" "$name.kicad_pcb"
  "$cli" pcb export pos --format csv --units mm --side front -o "$out/$name-POS.csv" "$name.kicad_pcb"
  "$cli" pcb render --side top --quality basic --width 1100 --height 990 -o "$out/$name.png" "$name.kicad_pcb"
done
python3 audit.py "$work" | tee "$out/reports/geometry.txt"
