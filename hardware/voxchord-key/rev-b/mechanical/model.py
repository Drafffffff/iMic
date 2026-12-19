"""VoxChord Key solid model. Millimetres. Run with Python 3.12 and requirements.txt.
Layout XY is the KiCad top view (Y down). Reflect once to export right-handed parts.
SLA fits by default. Pass --process fdm --out stl-fdm for wider sliding clearance.
"""
import argparse
from pathlib import Path
import json
import math
import itertools
import numpy as np
import manifold3d as mf
import trimesh

HERE = Path(__file__).resolve().parent
D = json.loads((HERE.parent/"layout.json").read_text())
M, CS = mf.Manifold, mf.CrossSection
W,H,Z = D["case"]
# Board origin is inset 1.50 mm on each edge.
P=D["components"]
def at(ref):
    x,y=P[ref][:2]
    return x+1.5,y+1.5
kx,ky=at("SW1")
mx,my=at("MK1")
micx,micy=mx,my-1.1
ledx,ledy=at("D2")
ux,uy=at("J2")
holes=[(x+1.5,y+1.5) for x,y in D["holes"]]
floor,pcb,top,roof=1.0,6.05,6.85,10.65
def box(x,y,b,w,h,t):
    return M.cube((w,h,t)).translate((x,y,b))
def column(x,y,b,r,t,r2=None):
    return M.cylinder(t,r,r if r2 is None else r2,48).translate((x,y,b))
def profile(x,y,w,h,r):
    return CS.square((w-2*r,h-2*r)).offset(r,mf.JoinType.Round,quality=48).translate((x+r,y+r))
def slab(x,y,b,w,h,t,r=.8):
    return profile(x,y,w,h,r).extrude(t).translate((0,0,b))
def union(items):
    return M.batch_boolean(items,mf.OpType.Add)
def section(points,b,t):
    return CS([points]).extrude(t).translate((0,0,b))
def mesh(m):
    raw=m.mirror((0,1,0)).to_mesh()
    return trimesh.Trimesh(vertices=raw.vert_properties[:,:3],faces=raw.tri_verts,process=True)

def design(process):
    gap=.26 if process=='fdm' else .15
    seam=6.95
    steps=[slab(t,t,h,W-2*t,H-2*t,.01,2.55-t) for t,h in
           [(.4,0),(0,.4),(0,Z-.41),(.4,Z-.01)]]
    outer=M.batch_hull(steps)
    shell=outer-slab(1.15,1.15,floor,W-2.30,H-2.30,roof-floor,1)
    base=shell ^ box(-1,-1,-1,W+2,H+2,seam+1)
    lid=shell ^ box(-1,-1,seam,W+2,H+2,Z-seam+1)
    # Counterbored at the seam by the PCB itself. The two boss halves clamp
    # the two unplated PCB holes, a thread-forming screw enters from above.
    for x,y in holes:
        base+=column(x,y,.5,2.1,pcb-.5)
        base-=column(x,y,1.35,.825,pcb)
        lid+=column(x,y,top+.03,2.05,roof-top)
        lid-=column(x,y,top,1.12,7)
        lid-=column(x,y,Z-1.06,1.12,1.12,2.24)
    # Unpopulated areas only. Keep the cell, solder fillets and antenna clear.
    for x,y,w,h in [(8.5,4.3,8,1.2),(2.1,29.7,3,1.2),(5.3,30.4,1.2,2),
                    (10.4,22.4,3.5,2.2),(24,3,2,1.7),(32,22.4,1.5,2)]:
        base+=box(x,y,.6,w,h,pcb-.6)
    for x,y in [(3.3,12.1),(26,5.2),(2.75,30.3),(33.6,28.2)]:
        lid+=column(x,y,top+.09,.86,roof-top)
    # 32.5 x 13 x 4.30 maximum protected pack, 0.20 adhesive, 0.55 headroom.
    bx,by,bw,bh=2.25,6.12,32.5,13
    cell=slab(bx,by,1.2,bw,bh,4.30,.52)
    for y in [by-1.3,by+bh+.35]:
        for x in [6,22]:
            base+=box(x,y,.6,5,.85,2.35)
    for y in [8.2,15.8]:
        base+=box(1.03,y,.65,.85,2,2)
    # USB mouth at case X=.51. Relief admits a plug 12.5 x 5.6.
    relief=box(-2,uy-6.4,5.65,2.82,12.8,5.72)
    opening=box(-2,uy-5.04,6.40,4,10.08,4.2)
    base=base-relief-opening
    lid=lid-relief-opening
    kw,kh=12.2,6.5
    x0,y0=kx-kw/2,ky-kh/2
    lid-=slab(x0-gap,y0-gap,roof-.08,kw+gap*2,kh+gap*2,2,1.22+gap)
    cap=slab(x0-.84,y0-.84,roof-.90,kw+1.68,kh+1.68,.90,1.32)
    cap+=slab(x0,y0,roof-.11,kw,kh,Z-roof+.66,1.22)
    for sign in [-1,1]:
        gx=kx+sign*8.10
        lid+=column(gx,ky,8.12,.70,roof-8.10)
        ear=slab(gx-1.85,ky-1.78,roof-2.16,3.7,3.56,2.16,.82)
        bore=M.batch_hull([column(gx+d,ky,roof-2.3,.70+gap,2.6)
                           for d in ([-.18,.18] if sign==1 else [0])])
        cap+=ear-bore
        cap+=column(kx+sign*4.7,ky,top+.35,.82,roof-top-.9)
    cap+=column(kx,ky,top+2.6,1.02,.5)
    for i,h in enumerate([1.15,2.3,3.4,2.3,1.15]):
        cap-=slab(kx+(i-2)*1.45-.34,ky-h/2,Z+.24,.68,h,.6,.30)
    # Foam seals against the 2 mm mic face. The 0.65 port is 0.9 from
    # the north edge. The plenum is above the narrow throat, no board hole.
    duct=slab(mx-1.4,my-2.15,8.45,2.8,4.30,roof-8.43,.45)
    duct-=column(micx,micy,8.3,.68,3)
    # Close the underside of the lateral plenum before drilling the grille.
    duct+=(slab(micx-2.95,micy-1.53,roof-1.02,5.9,3.06,1.04,.64)
           -column(micx,micy,roof-1.2,.68,1.6))
    lid+=duct
    lid-=slab(micx-2.3,micy-.88,roof-.34,4.6,1.76,.88,.45)
    for dx in [-1.56,0,1.56]:
        lid-=column(micx+dx,micy,roof+.34,.46,1.8)
    lid-=column(ledx,ledy,roof-.08,1.04+gap,2.3)
    pipe=column(ledx,ledy,7.85,.92,roof-7.85)+column(ledx,ledy,roof-.72,1.74,.72)
    pipe+=column(ledx,ledy,roof-.04,1.04,Z-roof)
    for i in range(9):
        lid-=box(19.75+i*1.23,30.36,Z-.22,.54,1.85 if i%4==0 else 1.08,.35)
    # CAD envelopes follow the actual board generator, including the USB tabs.
    carrier=box(1.5,1.5,pcb,34,34,.8)
    for x,y in holes:carrier-=column(x,y,5.8,1.18,1.5)
    for x in [29.8,33]:carrier-=column(x,3.85,5.8,.5,1.5)
    usb=box(ux-3.675,uy-4.47,top,7.35,8.94,3.28)
    usb-=box(ux-4,uy-3.95,top+.37,6.55,7.9,2.54)
    for x,w in [(1.61,.8),(5.79,1.10)]:
        for y in [-4.325,4.325]:
            tab=box(1.5+x-w/2,uy+y-.23,top-1.30,w,.46,1.30)
            carrier-=tab
            usb+=tab
    cx,cy=at('U1')
    module=box(cx-6.5,cy-9,top,13,18,.85)
    shield=slab(cx-5.75,cy-7.9,top+.85,11.50,12.2,2.3,.42)
    ant=slab(cx-4.15,cy+6.65,top+.85,8.3,1.82,1.1,.32)
    sw=box(kx-2.1,ky-1.6,top,4.2,3.2,1.6)+column(kx,ky,top+1.6,1.08,.9)
    mic=slab(mx-1,my-2,top,2,4,1.15,.15)-column(micx,micy,top+.87,.325,.6)
    parts=dict(base=base,lid=lid,keycap=cap,lightpipe=pipe,carrier=carrier,radio=module,
               soc=shield,antenna=ant,usb=usb,cell=cell,mic=mic,switch=sw)
    for ref,(_,_,w,h,t) in P.items():
        if not t or ref in ('U1','SW1','J2','MK1'):continue
        x,y=at(ref)
        parts['led' if ref=='D2' else ref]=box(x-w/2,y-h/2,top,w,h,t)
    for name,X,z,y in [('positive',29.8,2.2,11),('negative',33,4,14)]:
        route=[(35.18,y,z),(35.31,y,z),(35.31,5.1,z),(34.2,3.85,z),
               (X,3.85,z),(X,3.85,pcb-.44)]
        beads=[M.sphere(.43,20).translate(pt) for pt in route]
        parts[name]=union([M.batch_hull([a,b]) for a,b in zip(beads,beads[1:])])
    for i,(x,y) in enumerate(holes):
        screw=column(x,y,Z-10,.99,9.05)+column(x,y,Z-1.02,.99,.98,1.97)
        for w,h in [(.55,2.55),(2.55,.55)]:
            screw-=box(x-w/2,y-h/2,Z-.39,w,h,.6)
        parts[f'screw{i}']=screw
    return parts

def verify(parts):
    for a,b in itertools.combinations(parts,2):
        if a=='base' and b.startswith('screw'):continue
        volume=(parts[a]^parts[b]).volume()
        if volume>1e-4:raise ValueError(f'{a} / {b}: overlap {volume:.4f} mm³')
    for down in [0,.10,.30,.35]:
        cap=parts['keycap'].translate((0,0,-down))
        for name,m in parts.items():
            if name=='keycap':continue
            if name=='switch':m=m.translate((0,0,-max(0,down-.1)))
            if (cap^m).volume()>1e-4:raise ValueError(f'key stroke {down} / {name}')
    for a in ['keycap','lid','base','lightpipe']:
        assert len(parts[a].decompose())==1, a
        print(a,round(parts[a].volume(),1),'mm3')
    print('Rigid-solid intersections and four key positions passed.')

if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('--process',choices=['fdm','sla'],default="sla")
    ap.add_argument('--out',type=Path,default=HERE/'stl')
    ap.add_argument('--scene',type=Path)
    args=ap.parse_args()
    parts=design(args.process)
    verify(parts)
    args.out.mkdir(parents=True,exist_ok=True)
    if args.scene:args.scene.mkdir(parents=True,exist_ok=True)
    for name,part in parts.items():
        m=mesh(part)
        if not m.is_watertight or not m.is_volume:raise ValueError(name)
        if args.scene:
            m.export(args.scene/(name+'.stl'))
            cut=part ^ box(-2,-2,-2,44,ky+2,24)
            (args.scene/'section').mkdir(exist_ok=True)
            path=args.scene/'section'/(name+'.stl')
            if cut.volume()>1e-6:mesh(cut).export(path)
            else:path.unlink(missing_ok=True)
        if name in ['base','lid','keycap','lightpipe']:
            if name in ['lid','keycap']:m.apply_transform(trimesh.transformations.rotation_matrix(math.pi,[1,0,0]))
            m.apply_translation(-m.bounds[0])
            m.export(args.out/(name+'.stl'))
