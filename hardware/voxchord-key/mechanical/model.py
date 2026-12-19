"""VoxChord Key solid model. Millimetres. Run with Python 3.12 and requirements.txt.
Layout XY is the KiCad top view (Y down). Reflect once to export right-handed parts.
FDM is the default. Generate SLA fits separately with --process sla --out <directory>.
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
z = D["z"]
cx,cy = D["module"]
kx,ky = D["switch"]
micx,micy = cx-8.9535,cy+4.572
ledx,ledy = cx+7.6835,cy+5.715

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
    keywidth,keydepth=13.5,7.2
    roof=z['roof']
    seam=7.85
    bevel1=slab(.4,.4,0,W-.8,H-.8,.01,1.8)
    bevel2=slab(0,0,.4,W,H,.01,2.2)
    bevel3=slab(0,0,Z-.41,W,H,.01,2.2)
    bevel4=slab(.4,.4,Z-.01,W-.8,H-.8,.01,1.8)
    outer=union([M.batch_hull([bevel1,bevel2]),slab(0,0,.4,W,H,Z-.8,2.2),
                 M.batch_hull([bevel3,bevel4])])
    inner=slab(1.4,1.4,z['floor'],W-2.8,H-2.8,roof-z['floor'],1.05)
    shell=outer-inner
    base=shell ^ box(-1,-1,-1,W+2,H+2,seam+1)
    lid=shell ^ box(-1,-1,seam,W+2,H+2,Z-seam+1)
    # Shallow tongue interrupted beside the carrier's long edge and at the USB side.
    for x,y,w,h in [(1.35,7,.8,10),(7,33.85,6,.8)]:
        tongue=box(x,y,seam-.6,w,h,1.3)
        base+=tongue
        lid-=box(x-gap,y-gap,seam-.01,w+2*gap,h+2*gap,.8)
    # M2 flat head; drill and tap printed pilot holes to suit the selected material.
    for x,y in D['bosses']:
        base+=column(x,y,.15,2.55,roof-.15) - column(x,y,4.6,.83,roof)
        lid-=column(x,y,seam-.01,2.55+gap,roof-seam+.01)
        lid-=column(x,y,roof-.1,1.12,2.2)
        lid-=column(x,y,Z-.95,1.12,1.0,2.12)
    # Switch loads transfer through the paddle support to floor, away from pouch.
    for x,y in D['holes']:
        foot=column(x,y,.4,1.7,z['carrier']-.4)
        if x>30:foot-=box(x-4,y-2,0,3.8,4,6.18)
        base+=foot+column(x,y,z['carrier']-.03,.82,.97)
        if x<8:  # Offset clamp clears captive cap flange.
            lid+=box(4.15,22.35,z['carrier_top']+.15,1.0,1.1,roof-z['carrier_top'])
            continue
        lid+=column(x,y,z['carrier_top']+.15,1.55,roof-z['carrier_top'])-column(x,y,z['carrier_top'],1.08,1.1)
    base+=box(10.3,25.1,.3,5.4,3.4,z['carrier']-.3)
    # Edge shelf under the radio tongue away from battery; lid steady at free corner.
    base+=box(32.24,2.2,.4,1.20,3.8,z['carrier']-.4)
    base+=box(cx-12.15,cy-6.45,.4,1.42,2.8,z['module_top']-.5)
    # Cell guided laterally, with free headroom for cell spread and soft adhesive below.
    bx,by,bw,bl,bt=D['cell']
    for x in [bx-1.15,bx+bw+.35]:
        base+=box(x,by+5,.4,.8,20,2.35)
    for y in [by-1.1,by+bl+.35]:
        base+=box(bx+2,y,.4,bw-4,.75,2.35)
    # Flat-topped opening splits with the lid. Shell around the mating face is relieved.
    usb_hole=box(W-3.4,cy-5.1,8.16,5,10.2,4.1)
    relief=box(35.15,cy-6.25,7.4,3,12.5,5.7)
    base=base-usb_hole-relief
    lid=lid-usb_hole-relief
    # Integral key skirt catches the underside of the roof. Lands stop its travel at .35 mm.
    x0,y0=kx-keywidth/2,ky-keydepth/2
    lid-=slab(x0-gap,y0-gap,roof-.1,keywidth+2*gap,keydepth+2*gap,3,1.2+gap)
    flange=slab(x0-.9,y0-.9,roof-.85,keywidth+1.8,keydepth+1.8,.85,1.38)
    cap=flange+slab(x0,y0,roof-.12,keywidth,keydepth,Z-roof+.72,1.2)
    # One round bearing and one X-slotted bearing avoid overconstraining two printed pins.
    for sign in (-1,1):
        gx=kx+sign*8.7
        lid+=column(gx,ky,roof-3.0,.78,3.04)
        ear=slab(gx-2.0,ky-1.9,roof-2.2,4,3.8,2.2,.9)
        if sign<0:
            bore=column(gx,ky,roof-2.3,.78+gap,2.5)
        else:
            bore=M.batch_hull([column(gx+off,ky,roof-2.3,.78+gap,2.5) for off in [-.23,.23]])
        cap+=ear-bore
    # Switch top z=9.75, clearance .10, nominal click after .30 mm.
    cap+=column(kx,ky,z['carrier_top']+2.6,1.10,roof-.77-(z['carrier_top']+2.6))
    for dx in [-5.3,5.3]:
        # Cap stops contact bare mask outside the switch at full stroke.
        cap+=column(kx+dx,ky,z['carrier_top']+.35,.85,roof-.78-(z['carrier_top']+.35))
    # Tactile record glyph and grip lines recessed on printed key.
    for dx in [-3.8,3.8]:
        cap-=slab(kx+dx-.3,ky-1.7,Z+.31,.6,3.4,.5,.22)
    cap-=column(kx,ky,Z+.31,1.1,.6)
    # Top-port microphone, narrow gasket landing and shared under-grille plenum.
    duct=slab(micx-1.6,micy-2.1,10.00,3.2,4.2,roof-9.98,.5)
    duct-=slab(micx-.82,micy-1.52,9.85,1.64,3.04,roof-9.6,.42)
    lid+=duct
    lid-=slab(micx-1.05,micy-2.25,roof-.02,2.1,4.5,.72,.4)
    for dy in [-1.55,0,1.55]:
        lid-=column(micx,micy+dy,roof+.55,.48,2)
    # Light pipe slips in from inside; flange bonded to roof. Keep the LED unloaded.
    lid-=column(ledx,ledy,roof-.01,1.0+gap,2)
    pipe=column(ledx,ledy,9.65,.90,roof-9.65)+column(ledx,ledy,roof-.55,1.6,.55)+column(ledx,ledy,roof-.02,1.,Z-roof)
    pipe-=box(ledx-2,ledy-3,9,4,1.93,5)
    # Fine recessed index marks: repeatable even with no decal.
    for i in range(6):
        lid-=box(4.8+1.5*i,8.2,Z-.22,.5,1.4 if i%3==0 else .85,.35)
    carrier=section(D['board'],z['carrier'],.8)
    x1,y1,x2,y2=D['swd_window']
    carrier-=box(x1,y1,6,x2-x1,y2-y1,2)
    for x,y in D['holes']:carrier-=column(x,y,6,1.05,2)
    for x,y in D['cell_pads'].values():carrier-=column(x,y,6,.425,2)
    module=slab(cx-10.4775,cy-8.89,z['module_bottom'],20.955,17.78,z["module_top"]-z["module_bottom"],1.905)
    usb=box(cx+4.6355,cy-4.5,z['module_top'],7.35,9,3.21)
    # Shell, contacts and mouth represented separately for section/render.
    usb-=box(cx+5.9,cy-3.85,z['module_top']+.4,7,7.7,2.45)
    mic=box(micx-1.325,micy-1.75,z['module_top'],2.65,3.5,.94)
    indicator=box(ledx-.65,ledy-.65,z['module_top'],1.3,1.3,.7)
    antenna=box(cx-9.4056-.8,cy-1.7983-1.6,z['module_top'],1.6,3.2,1.3)
    radio_chip=slab(cx-7.06,cy-6.30,z['module_top'],10.6,12.6,2.00,.20)
    sw=box(kx-2.1,ky-1.6,z['carrier_top'],4.2,3.2,1.6)+column(kx,ky,z['carrier_top']+1.6,1.08,.9)
    cell=slab(bx,by,z['cell'],bw,bl,bt,.9)
    pieces={'base':base,'lid':lid,'keycap':cap,'lightpipe':pipe,'carrier':carrier,
        'radio':module,'usb':usb,'mic':mic,'led':indicator,'antenna':antenna,
        'soc':radio_chip,'switch':sw,'cell':cell}
    # Protected pack leads are dressed in the south bay. Envelopes stop at the
    # mask on the underside; the stripped ends enter J1's plated holes.
    for name,route in {
        'positive':[(bx,32.85,3.75),(16.7,32.85,3.75),(14.8,32.85,4.0),(8.0,32.5,4.3),(*D['cell_pads']['positive'],5.0),(*D['cell_pads']['positive'],5.93)],
        'negative':[(bx,31.45,3.75),(16.8,31.45,3.75),(15,30.0,4.2),(8.1,30.0,4.55),(*D['cell_pads']['negative'],5.0),(*D['cell_pads']['negative'],5.93)]
    }.items():
        balls=[M.sphere(.5,16).translate(v) for v in route]
        pieces[name]=union([M.batch_hull([a,b]) for a,b in zip(balls,balls[1:])])-cell
    for i,(x,y) in enumerate(D['bosses']):
        screw=column(x,y,Z-8,.98,7.05)+column(x,y,Z-.96,1.0,.91,1.92)
        screw-=box(x-.25,y-1.4,Z-.36,.5,2.8,.5)
        pieces[f'screw{i}']=screw
    return pieces

def verify(parts):
    # Exact triangle-solid intersections for rigid parts. Female pilot vs screw
    # represents intentional thread engagement. Actuator stroke is assessed separately.
    for a,b in itertools.combinations(parts,2):
        if a=='base' and b.startswith('screw'):continue
        volume=(parts[a]^parts[b]).volume()
        if volume>1e-4:raise ValueError(f'{a} / {b}: overlap {volume:.4f} mm³')
    for down in [0,.10,.30,.35]:
        cap=parts['keycap'].translate((0,0,-down))
        for name in ['lid','base','carrier','cell']:
            if (cap^parts[name]).volume()>1e-4:raise ValueError(f'key stroke {down} / {name}')
    print('Rigid-solid intersections and four key positions passed.')

if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('--process',choices=['fdm','sla'],default='fdm')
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
        if args.scene:m.export(args.scene/(name+'.stl'))
        if name in ['base','lid','keycap','lightpipe']:
            if name in ['lid','keycap']:m.apply_transform(trimesh.transformations.rotation_matrix(math.pi,[1,0,0]))
            m.apply_translation(-m.bounds[0])
            m.export(args.out/(name+'.stl'))
