"""Independent planar geometry and order-archive checks. pip install sexpdata shapely"""
from collections import defaultdict
from itertools import combinations
import json
import math
from pathlib import Path
from zipfile import ZipFile
import sexpdata
from shapely.geometry import LineString, Point, Polygon, box
from shapely.ops import polygonize, unary_union

base=Path(__file__).resolve().parent
spec=json.loads((base.parent/'layout.json').read_text())
pcb=sexpdata.loads((base/'VoxChord-Key.kicad_pcb').read_text())
def fields(node,name):
    return [v for v in node if isinstance(v,list) and str(v[0])==name]
def val(node,name):
    return fields(node,name)[0][1:]
def at(xy):
    return tuple(map(float,xy[:2]))
def disk(p,r):
    return Point(p).buffer(r,quad_segs=64)
outline=Polygon(spec['board'])
window=box(*spec['swd_window'])
holes=[disk(p,1.05) for p in spec['holes']]
substrate=outline.difference(unary_union([window,*holes]))
edges=[LineString([at(val(line,'start')),at(val(line,'end'))]) for line in fields(pcb,'gr_line')]
loops=list(polygonize(edges))
assert len(loops)==2 and any(loop.exterior.equals(outline.exterior) for loop in loops)
assert any(loop.exterior.equals(window.exterior) for loop in loops)
assert len(fields(pcb,'gr_circle'))==len(holes)
for circle,p in zip(fields(pcb,'gr_circle'),spec['holes']):
    assert at(val(circle,'center'))==tuple(p)
    assert math.isclose(math.dist(p,at(val(circle,'end'))),1.05)
regions=defaultdict(list)
drills=[]
widths=[]
annuli=[]
cell_wire_pads=[]
smt_pads=[]
def put(polygon,net,layers):
    for layer in layers:regions[layer].append((net,polygon))
for fp in fields(pcb,'footprint'):
    x,y=at(val(fp,'at'))
    ref=next(prop[2] for prop in fields(fp,'property') if prop[1]=='Reference')
    for pad in fields(fp,'pad'):
        px,py=at(val(pad,'at')); p=(x+px,y+py)
        w,h=at(val(pad,'size'))
        layers=val(pad,'layers')
        if pad[3]==sexpdata.Symbol('circle'):shape=disk(p,w/2)
        elif pad[3]==sexpdata.Symbol('oval'):
            shape=LineString([(p[0],p[1]-(h-w)/2),(p[0],p[1]+(h-w)/2)]).buffer(w/2,quad_segs=64)
        else:shape=box(p[0]-w/2,p[1]-h/2,p[0]+w/2,p[1]+h/2)
        if ref=='J1':cell_wire_pads.append(shape)
        elif ref in ('SW1','D1'):smt_pads.append(shape)
        put(shape,val(pad,'net')[0],['F.Cu','B.Cu'] if '*.Cu' in layers else ['F.Cu'])
        if fields(pad,'drill'):
            d=float(val(pad,'drill')[0]);drills.append(d);annuli.append((min(w,h)-d)/2)
for via in fields(pcb,'via'):
    w=float(val(via,'size')[0]);d=float(val(via,'drill')[0])
    drills.append(d);annuli.append((w-d)/2)
    put(disk(at(val(via,'at')),w/2),val(via,'net')[0],['F.Cu','B.Cu'])
for seg in fields(pcb,'segment'):
    w=float(val(seg,'width')[0]);widths.append(w)
    shape=LineString([at(val(seg,'start')),at(val(seg,'end'))]).buffer(w/2,quad_segs=64)
    put(shape,val(seg,'net')[0],val(seg,'layer'))
gaps=[];edge=[]
for layer,items in regions.items():
    for net,shape in items:
        assert substrate.contains(shape)
        edge.append(substrate.boundary.distance(shape))
        assert shape.disjoint(box(12.7,2.85,18.7,21.25))
    gaps.extend(a.distance(b) for (na,a),(nb,b) in combinations(items,2) if na!=nb)
assert min(widths)>=.20 and min(gaps)>=.20 and min(edge)>=.50
fixture_gap=min(a.distance(b) for a in cell_wire_pads for b in smt_pads)
assert fixture_gap>=3.05, 'JLC fixture clearance between cell wire pads and SMT leads'
assert min(drills)>=.30 and min(annuli)>=.15
pkg=base/'fabrication/VoxChord-Key-gerber.zip'
with ZipFile(pkg) as z:
    suffixes={Path(n).suffix for n in z.namelist()}
    assert {'.gtl','.gbl','.gts','.gbs','.gto','.gbo','.drl','.gm1','.gtp'}<=suffixes
    assert z.testzip() is None
    for name in z.namelist():
        assert z.read(name)==(base/'fabrication/gerber'/name).read_bytes()
print(f"PASS carrier {outline.bounds[2]-outline.bounds[0]:.2f} × {outline.bounds[3]-outline.bounds[1]:.2f} mm")
print(f"Minimum track {min(widths):.3f}; unlike-net clearance {min(gaps):.3f}; copper to routed edge {min(edge):.3f} mm")
print(f"Cell lead to SMT pad spacing {fixture_gap:.3f} mm (JLC fixture target >=3.05 mm)")
print(f"PTH drills {sorted(set(drills))}; minimum annulus {min(annuli):.3f} mm")
print(f"NPTH Ø2.10 × 2, SWD routed window {window.bounds[2]-window.bounds[0]:.2f} × {window.bounds[3]-window.bounds[1]:.2f} mm")
print("Both copper layers clear of antenna rectangle; archive CRC, layer set and source plot bytes match.")
