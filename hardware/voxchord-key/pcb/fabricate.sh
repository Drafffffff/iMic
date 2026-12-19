#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
cli=${KICAD_CLI:-kicad-cli}
name=VoxChord-Key
mkdir -p fabrication/{gerber,reports}
"$cli" sch erc --exit-code-violations -o fabrication/reports/ERC.txt "$name.kicad_sch"
"$cli" pcb drc --schematic-parity --exit-code-violations -o fabrication/reports/DRC.txt "$name.kicad_pcb"
"$cli" sch export pdf -o fabrication/schematic.pdf "$name.kicad_sch"
"$cli" pcb export gerbers --layers F.Cu,B.Cu,F.Mask,B.Mask,F.Paste,F.Silkscreen,B.Silkscreen,Edge.Cuts -o fabrication/gerber/ "$name.kicad_pcb"
"$cli" pcb export drill -o fabrication/gerber/ "$name.kicad_pcb"
"$cli" pcb export pos --format csv --units mm --side front -o fabrication/positions.csv "$name.kicad_pcb"
"$cli" pcb render --side top --quality basic --width 1000 --height 850 -o fabrication/carrier.png "$name.kicad_pcb"
python3 - <<'PY'
import csv
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
out=Path("fabrication")
with ZipFile(out/"VoxChord-Key-gerber.zip","w",ZIP_DEFLATED) as f:
    for path in sorted((out/"gerber").iterdir()): f.write(path,path.name)
with (out/"positions.csv").open() as f, (out/"JLC-CPL.csv").open("w",newline="") as dest:
    wr=csv.writer(dest,lineterminator="\n");wr.writerow(["Designator","Mid X","Mid Y","Layer","Rotation"])
    for row in csv.DictReader(f):
        if row["Ref"] in ["SW1","D1"]:
            wr.writerow([row["Ref"],row["PosX"],row["PosY"],"Top",row["Rot"]])
PY
