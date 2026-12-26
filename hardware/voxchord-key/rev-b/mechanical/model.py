"""VoxChord Key solid model. Millimetres. Run with Python 3.12 and requirements.txt.
Layout XY is the KiCad top view (Y down). Reflect once to export right-handed parts.
SLA fits by default. Pass --process fdm --out stl-fdm for wider sliding clearance.
"""
import argparse
from pathlib import Path
import json
import math
import itertools
import sexpdata as sx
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
pitch=1.70
kw,kh=8*pitch,5*pitch
lx,ly=W-(kx-kw/2),ky
grille=[(kx-kw/2+(i+.5)*pitch,H-ky+(j-1)*pitch)
        for i in range(5) for j in range(3)]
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
def mesh(m):
    raw=m.mirror((0,1,0)).to_mesh()
    return trimesh.Trimesh(vertices=raw.vert_properties[:,:3],faces=raw.tri_verts,process=True)

def direct_optics(lid, reinforced):
    # Keep the axis normal to the board. The tail carries adhesive outside
    # the optical path and makes the installed lens large enough to handle.
    def rail(radius,b,t):
        return M.batch_hull([column(ledx,ledy+d,b,radius,t) for d in (0,8.4)])
    lid+=rail(3.25 if reinforced else 3.1,8.32,2.43)
    if reinforced:
        # Merge the long edge of the baffle into the adjacent case wall.
        lid+=box(35.20,ledy,8.32,.76,8.4,2.43)
    lid-=rail(2.10,8.17,2.48)
    lid-=column(ledx,ledy,10.60,1.10,2.00)
    lens=rail(1.85,9.35,1.30) if reinforced else rail(1.85,9.45,1.20)
    lens+=column(ledx,ledy,7.85,1.32,1.80)
    lens+=column(ledx,ledy,10.55,.85,Z-10.59+(.40 if reinforced else 0))
    return lid,lens

# Four columns clear the raised J2 shell and the module shield.
ports=[(9.85+i*pitch,H-ky+(j-1)*pitch) for i in range(4) for j in range(3)]
# Retain the electrical datums and the inside depth of the battery bay.
# Only the exterior grows in the reinforced series.
wide_ports=[(12.35+i*2.25, H-ky+j*2.25) for i in (-1,0,1) for j in (-1,0,1)]
def open_duct(lid, reinforced):
    # A separately printable tray. Both halves are accessible before bonding.
    def outline(extra,b,t):
        def pad(x,y,w,h):
            return slab(x-extra,y-extra,b,w+2*extra,h+2*extra,t,(.28 if reinforced else .6)+extra)
        if reinforced:
            return pad(8.23,24.65,8.22,8.15)+pad(5.90,28.98,5.35,6.10)
        return pad(8.23,25.40,8.22,6.70)+pad(6.00,28.98,5.25,5.62)
    if reinforced:
        # Open the registration lip toward USB rather than crowd the plug.
        # The gasket seals against the continuous flat land at Z8.45.
        tray=outline(0,8.58,2.27)
        tray+=slab(5.95,29.03,8.16,4.40,5.93,.94,.22)
        tray-=slab(mx-1.18,28.8,8,2.36,5.13,.45,.15)
        chamber=slab(9.27,25.70,9.88,6.11,6.04,1.2,.60)
        chamber+=slab(7.38,29.99,9.88,3.40,1.70,1.2,.55)
    else:
        tray=outline(0,8.82,2.03)
        # Mouth at Z8.45; the foam pocket registers on the MEMS can.
        tray+=slab(mx-1.85,my-2.8,8.16,3.7,5.6,.94,.60)
        tray-=slab(mx-1.18,my-2.15,8,2.36,4.30,.45,.20)
        chamber=slab(9.12,26.27,9.88,6.56,4.86,1.2,.6)
        chamber+=slab(7.42,29.65,9.88,3.40,1.76,1.2,.60)
    tray-=chamber
    tray-=column(micx,micy,8.20,.65,2.90)
    lid-=outline(.24,10.48,.37)
    for x,y in (wide_ports if reinforced else ports):
        lid-=column(x,y,10.75,.55,1.85)
    return lid,tray

def design(process):
    reinforced=process=='reinforced'
    direct=process in ('straight','reinforced')
    skin=Z+(.40 if reinforced else 0)
    high=Z+(.80 if reinforced else .55)
    gap=.50 if direct else (.26 if process=='fdm' else .15)
    seam=6.95
    steps=[slab(t,t,h,W-2*t,H-2*t,.01,2.55-t) for t,h in
           [(.4,0),(0,.4),(0,Z-.41),(.4,Z-.01)]]
    if reinforced:
        # 1.30 walls and floor. The recessed screw seats stay at Z0.
        steps=[slab(t-.15,t-.15,h,W+.30-2*t,H+.30-2*t,.01,2.70-t)
               for t,h in [(.30,-.30),(0,0),(0,skin-.11),(.10,skin-.01)]]
    outer=M.batch_hull(steps)
    shell=outer-slab(1.15,1.15,floor,W-2.30,H-2.30,roof-floor,1)
    base=shell ^ box(-1,-1,-1,W+2,H+2,seam+1)
    lid=shell ^ box(-1,-1,seam,W+2,H+2,Z-seam+1)
    # Bottom-entry screws leave an unbroken face. Keep the PCB hole axes.
    for x,y in holes:
        base+=column(x,y,.5,2.13 if reinforced else 2.1,pcb-.5)
        if reinforced:base-=column(x,y,-.4,2.12,.40)
        base-=column(x,y,-.1,1.12,pcb+.2)
        base-=column(x,y,-.06,2.07,.95,1.12)
        lid+=column(x,y,top+.03,2.05,roof-top)
        lid-=column(x,y,top,.825,10.60-top)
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
            if reinforced:
                # Thicken toward the outside without reducing the pack space.
                base+=box(x,y-(.45 if y<by else 0),.6,5,1.30,2.35)
            else:
                base+=box(x,y,.6,5,.85,2.35)
    for y in [8.2,15.8]:
        base+=box(1.03,y,.65,.85,2,2)
    # USB mouth at case X=.51. Relief admits a plug 12.5 x 5.6.
    relief=box(-2,uy-6.4,5.65,2.82,12.8,5.72)
    opening=box(-2,uy-5.04,6.40,4,10.08,4.2)
    if reinforced:
        # Carry plug clearance all the way through the side. The old
        # two-step rebate left a 0.33 mm unsupported flange.
        relief=box(-2,uy-6.4,5.65,3.16,12.8,5.72)
    base=base-relief-opening
    lid=lid-relief-opening
    if reinforced:
        # Return the port surround over the board, above the split. Leave a
        # continuous path for the plug overmould and the PCB during assembly.
        rim=box(.72,uy-6.65,7.10,1.60,13.30,4.38)
        lid+=rim-box(.5,uy-4.95,7,2.1,9.90,3.54)
        base+=box(.72,uy-6.4,4.5,1.28,12.8,1.33)
    # 1.70 pitch. The two registers reflect about the horizontal midline.
    x0,y0=kx-kw/2,ky-kh/2
    def key_edge(inset,z,t):
        return slab(x0+inset,y0+inset,z,kw-2*inset,kh-2*inset,t,1.7-inset)
    lid-=key_edge(-gap,roof-.08,2.3)
    lid-=M.batch_hull([key_edge(-gap,skin-.16,.01),key_edge(-gap-.16,skin,.01)])
    flange=1.02 if reinforced else .90
    cap=key_edge(-1.25 if direct else -.82,roof-flange,flange)
    for x,y in holes:
        cap-=column(x,y,8,2.38,4)
    cap+=key_edge(0,roof-.11,high-roof-.09)
    cap+=M.batch_hull([key_edge(0,high-.21,.01),key_edge(.20,high-.01,.01)])
    # Shallow circular finger mark, flat centre and sloping edge.
    cap-=column(kx,ky,high-.30,1.06,.32,1.40)
    gy=ky+(.24 if reinforced else 0)
    for sign in [-1,1]:
        gx=kx+sign*(kw/2+(2.25 if direct else 2.05))
        lid+=column(gx,gy,8.12,.70,roof-8.10)
        if reinforced:
            ear=slab(gx-2.3,gy-2.13,roof-2.16,4.6,4.26,2.16,1.0)
        elif direct:
            ear=slab(gx-2.3,ky-2.20,roof-2.16,4.6,4.4,2.16,1.0)
        else:
            ear=slab(gx-1.85,ky-1.78,roof-2.16,3.7,3.56,2.16,.82)
        bore=M.batch_hull([column(gx+d,gy,roof-2.3,.70+gap,2.6)
                           for d in ([-.18,.18] if sign==1 else [0])])
        cap=(cap+ear)-bore if direct else cap+(ear-bore)
        cap+=column(kx+sign*4.7,ky,top+.35,.82,roof-top-.9)
    if direct:
        # Clear both the flange and the guide ear at full lateral play.
        for x,y in holes:cap-=column(x,y,8,2.67,4)
    cap+=column(kx,ky,top+2.6,1.02,.5)

    gasket=slab(mx-.975,my-1.95,8,1.95,3.9,.45,.16)-column(micx,micy,7.9,.65,.7)

    if direct:
        lid,tray_part=open_duct(lid,reinforced)
        lid,pipe=direct_optics(lid,reinforced)
    else:
        # A closed comb manifold. Two internal ribs bridge the perforated face
        # to the floor. The common header feeds only the gasketed top port.
        ax,ay=grille[0]
        ex,ey=grille[-1]
        def tray(margin,b,t):
            return slab(ax-margin,ay-margin,b,ex-ax+2*margin,ey-ay+2*margin,t,margin)
        duct=tray(1.35,9.52,1.3)
        duct+=slab(mx-1.42,my-2.35,8.45,2.84,4.70,1.25,.46)
        # Raised floor above the projecting corner of J2.
        duct-=box(0,0,8,8.12,28.88,2.35)
        # Locating rim captures the die-cut foam while clearing the MEMS can.
        duct+=slab(mx-1.85,my-2.82,8.16,3.7,5.64,1.40,.56)-slab(
            mx-1.18,my-2.15,8,2.36,4.30,.45,.20)
        lid+=duct
        plenum=tray(.63,10.20,1.17)-box(0,0,9,8.82,29.58,1.86)
        for y in (ay+pitch/2,ey-pitch/2):
            plenum-=box(9.05,y-.32,10,6,.64,2)
        lid+=column(micx,micy,9.53,1.37,1.2)
        lid-=plenum
        lid-=column(micx,micy,8.3,.65,3.07)
        for x,y in grille:
            lid-=column(x,y,11.15,.49,1)
        # Vertical insertion from below. The keyed obround shoulder nests in a
        # blind seat. Its opaque skirt shields the entire skew guide down to D2.
        def capsule(r,z,t):
            return M.batch_hull([column(x,y,z,r,t) for x,y in [(ledx,ledy),(lx,ly)]])
        lid+=capsule(2.30+gap,7.10,3.70)
        lid-=capsule(1.54+gap,7,4.03)
        lid-=column(lx,ly,10.93,.85+gap,1.3)
        pipe=M.batch_hull([column(ledx,ledy,7.85,1.23,.07),
                           column(lx,ly,10.96,1.23,.07)])
        pipe+=capsule(1.54,10.39,.64)
        pipe+=column(lx,ly,11,.85,Z-11-.04)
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
    for y in [uy-2.89,uy+2.89]:
        carrier-=column(ux+2.605,y,pcb-.1,.30,1)
        usb+=column(ux+2.605,y,pcb,.25,.8)
    cx,cy=at('U1')
    module=box(cx-6.5,cy-9,top,13,18,.85)
    shield=slab(cx-5.75,cy-7.9,top+.85,11.50,12.2,2.3,.42)
    ant=slab(cx-4.15,cy+6.65,top+.85,8.3,1.82,1.1,.32)
    sw=box(kx-2.1,ky-1.6,top,4.2,3.2,1.6)+column(kx,ky,top+1.6,1.08,.9)
    mic=slab(mx-1,my-2,top,2,4,1.15,.15)-column(micx,micy,top+.87,.325,.6)
    parts=dict(base=base,lid=lid,keycap=cap,lightpipe=pipe,carrier=carrier,radio=module,
               soc=shield,antenna=ant,usb=usb,cell=cell,gasket=gasket,mic=mic,switch=sw)
    if direct:parts['tray']=tray_part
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
        parts[f'screw{i}']=screw.mirror((0,0,1)).translate((0,0,Z))
    return parts

def check_board(parts):
    """Read the released single board without invoking the PCB generator."""
    def children(node,key):
        return [n for n in node if isinstance(n,list) and str(n[0])==key]
    def field(node,key):
        return children(node,key)[0][1:]
    board=sx.loads((HERE.parent/'pcb/Key-B.kicad_pcb').read_text())
    assert field(field(board,'general'),'thickness')==[.8]
    edges=children(board,'gr_line')
    assert len(edges)==4 and {tuple(field(e,'start')) for e in edges}==set(map(tuple,D['board']))
    circles=[c for c in children(board,'gr_circle') if field(c,'layer')==['Edge.Cuts']]
    assert sorted(field(c,'center') for c in circles)==sorted(D['holes'])
    assert all(math.isclose(math.dist(field(c,'center'),field(c,'end')),1.18) for c in circles)
    # Rotated bounding boxes include copper, paste allowance and both PTH faces.
    pads=[]
    refs=set()
    npth=0
    for fp in children(board,'footprint'):
        ref=next(p[2] for p in children(fp,'property') if p[1]=='Reference')
        x,y,*angle=field(fp,'at')
        assert [x,y]==P[ref][:2] and field(fp,'layer')==['F.Cu'],ref
        refs.add(ref)
        a=math.radians(angle[0] if angle else 0)
        for pad in children(fp,'pad'):
            u,v,*orientation=field(pad,'at')
            w,h=field(pad,'size')
            if orientation and orientation[0]%180:w,h=h,w
            px=x+1.5+u*math.cos(a)+v*math.sin(a)
            py=y+1.5+v*math.cos(a)-u*math.sin(a)
            if str(pad[2])=='np_thru_hole':
                npth+=1
                assert ref=='J2' and math.isclose(px,ux+2.605) and math.isclose(abs(py-uy),2.89)
                assert field(pad,'drill')==[.6]
            low=top if str(pad[2])=='smd' else pcb-.12
            pads.append(box(px-w/2,py-h/2,low,w,h,top+.12-low))
    assert refs==P.keys() and len(pads)==137 and npth==2
    keepout=union(pads)
    for name in ['lid','base','lightpipe','cell','gasket','screw0','screw1','keycap']+(['tray'] if 'tray' in parts else []):
        solid=parts[name]
        if name=='keycap':solid=solid.translate((0,0,-.35))
        if (solid^keepout).volume()>1e-5:raise ValueError(f'{name} / pad clearance')
    print(f'{len(refs)} footprints, {len(pads)-npth} pads, {npth} guide holes and both screw axes passed.')

def check_manifold(parts,reinforced):
    # Close the exterior mouths with a plane and the outlet with MK1.
    # Only a single isolated air volume must remain inside the duct.
    direct='tray' in parts
    surface=wide_ports if reinforced else (ports if direct else grille)
    skin=Z+(.40 if reinforced else 0)
    level=10.34 if direct else 11.11
    block=box(5,24,7.9,12,11.5,skin-7.9)
    air=block-parts['lid']-parts['gasket']-parts['mic']
    if direct:air-=parts['tray']
    probe=column(micx,micy,8.05,.30,.25)
    channel,=[c for c in air.decompose() if (probe^c).volume()>.05]
    assert channel.volume()<60
    for x,y in surface:
        bore=column(x,y,level,.48,skin-level)
        assert (bore-channel).volume()<1e-5,(x,y)
    assert (column(micx,micy,8,.64,level-8)-channel).volume()<1e-5
    print(f'{len(surface)} open bores share one sealed path, air volume {channel.volume():.2f} mm³.')

    # Test each route, including the J2 step on the original, with a Ø0.40
    # witness. The rectilinear path via the header bounds the shortest path.
    lengths=[]
    for x,y in surface:
        via=(x,30.4) if direct else (micx,y)
        route=[(x,y,skin),(x,y,level),(*via,level),(micx,micy,level),(micx,micy,8)]
        lengths.append(sum(math.dist(a,b) for a,b in zip(route,route[1:])))
        for a,b in zip(route[1:3],route[2:4]):
            sweep=M.batch_hull([M.sphere(.20,24).translate(pt) for pt in [a,b]])
            assert (sweep-channel).volume()<1e-5,(x,y)
    print(f'Ø0.40 duct routes {min(lengths):.2f}–{max(lengths):.2f} mm.')

def check_fit(parts,reinforced):
    plug=box(-12,uy-6.25,5.71,12.5,12.5,5.6)
    for name in ('lid','base','usb'):
        assert (plug^parts[name]).volume()<1e-5,name
    # Check insertion from inside the detached lid, not just the seated fit.
    for dz in (.05,.4,.8,1.4,2,3,4):
        for name in ('keycap','lightpipe')+ (('tray',) if 'tray' in parts else ()):
            assert (parts[name].translate((0,0,-dz))^parts['lid']).volume()<1e-5,name
    # A continuous geometric sightline between D2 and the exit inside the
    # resin. This is a material continuity check, not a radiometric model.
    target=(ledx,ledy) if 'tray' in parts else (lx,ly)
    ray=M.batch_hull([column(ledx,ledy,7.85,.06,.01),column(*target,Z-.05+(.40 if reinforced else 0),.06,.01)])
    assert (ray-parts['lightpipe']).volume()<1e-5
    assert math.isclose(parts['keycap'].bounding_box()[5],12.75 if reinforced else 12.5)
    print('Plug, key and lightpipe insertion, optical continuity and Z height passed.')

def verify(parts):
    reinforced=parts['base'].bounding_box()[2]<-.1
    check_fit(parts,reinforced)
    check_board(parts)
    check_manifold(parts,reinforced)
    for a,b in itertools.combinations(parts,2):
        overlap=parts[a]^parts[b]
        if a=='lid' and b.startswith('screw'):
            overlap-=column(*holes[int(b[-1])],top,.995,10-top)
        volume=overlap.volume()
        if volume>1e-4:raise ValueError(f'{a} / {b}: overlap {volume:.4f} mm³')
    for down in [0,.10,.30,.35]:
        cap=parts['keycap'].translate((0,0,-down))
        for name,m in parts.items():
            if name=='keycap':continue
            if name=='switch':m=m.translate((0,0,-max(0,down-.1)))
            if (cap^m).volume()>1e-4:raise ValueError(f'key stroke {down} / {name}')
    if 'tray' in parts:
        # Sample the nominal lateral play as well as the centreline stroke.
        # This catches the screw boss touching an ear during an off-centre press.
        for angle in range(0,360,15):
            a=math.radians(angle)
            dx,dy=.49*math.cos(a),.49*math.sin(a)
            for down in (0,.10,.30,.35):
                cap=parts['keycap'].translate((dx,dy,-down))
                for name,solid in parts.items():
                    if name=='keycap':continue
                    if name=='switch':solid=solid.translate((0,0,-max(0,down-.10)))
                    if (cap^solid).volume()>1e-5:
                        raise ValueError(f'PTT lateral offset {angle}° at {down} / {name}')
        print('96 eccentric stroke positions passed (0.49 mm radial offset).')
    for a in ['keycap','lid','base','lightpipe']+(['tray'] if 'tray' in parts else []):
        assert len(parts[a].decompose())==1, a
        print(a,round(parts[a].volume(),1),'mm3')
    print('Rigid-solid intersections and four key positions passed.')

def cutaways(name,part,root,direct=False):
    # Local sections through the actuator, inlet and both ends of the pipe.
    # Rotate the latter onto the cutting plane before clipping (CAD Y down).
    xout,yout=(ledx,ledy) if direct else (lx,ly)
    axis=90 if direct else math.degrees(math.atan2(ledy-ly,ledx-lx))
    for label,x,y,angle,width,depth in [
        ('ptt',kx,ky,0,26,5),
        ('audio',11.35 if direct else 10.45,micy,0,12.25,4.5),
        ('light',(xout+ledx)/2,(yout+ledy)/2+(3.2 if direct else 0),axis,12.25,4.5)]:
        path=root/label/(name+'.stl')
        path.parent.mkdir(exist_ok=True)
        local=part.translate((-x,-y,0)).rotate((0,0,-angle))
        cut=local ^ box(-width/2,-depth,5.35,width,depth,8)
        if cut.volume()>1e-6:mesh(cut).export(path)
        else:path.unlink(missing_ok=True)

if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('--process',choices=['fdm','sla','straight','reinforced'],default="sla")
    ap.add_argument('--out',type=Path)
    ap.add_argument('--scene',type=Path)
    args=ap.parse_args()
    direct=args.process in ('straight','reinforced')
    if args.out is None:
        args.out=HERE/({'reinforced':'reinforced/stl','straight':'straight/stl','sla':'stl','fdm':'stl-fdm'}[args.process])
    parts=design(args.process)
    verify(parts)
    args.out.mkdir(parents=True,exist_ok=True)
    if args.scene:
        args.scene.mkdir(parents=True,exist_ok=True)
        (args.scene/'variant.json').write_text(json.dumps(dict(process=args.process)))
    for name,part in parts.items():
        m=mesh(part)
        if not m.is_watertight or not m.is_volume:raise ValueError(name)
        if args.scene:
            m.export(args.scene/(name+'.stl'))
            cutaways(name,part,args.scene,direct)
        if name in ['base','lid','keycap','lightpipe','tray']:
            if name in ['lid','keycap']:m.apply_transform(trimesh.transformations.rotation_matrix(math.pi,[1,0,0]))
            m.apply_translation(-m.bounds[0])
            path=args.out/(name+'.stl')
            if direct:
                w,h,t=sorted(m.extents)
                assert w>=5 or (w>=2 and t>=10),name
            m.export(path)
            saved=trimesh.load_mesh(path)
            assert saved.is_volume and saved.is_watertight,name
            assert math.isclose(saved.volume,part.volume(),rel_tol=1e-5),name
