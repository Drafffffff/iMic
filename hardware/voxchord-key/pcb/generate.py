"""Generate the two-layer carrier, its footprints and matching schematic. Python 3.10+."""
import json
from pathlib import Path
from uuid import NAMESPACE_URL, uuid5

ROOT = Path(__file__).resolve().parent
LAYOUT = json.loads((ROOT.parent/"layout.json").read_text())
PROJECT = "VoxChord-Key"
LIB = "VoxChord"
def uid(name):
    return str(uuid5(NAMESPACE_URL, "urn:voxchord:key:v1:" + str(name)))
def write(path, data):
    path.write_text("\n".join(line.rstrip() for line in data.splitlines()) + "\n")
def xy(point):
    return " ".join(f"{n:.5f}".rstrip("0").rstrip(".") if n else "0" for n in point)
def plus(a,b):
    return tuple(x+y for x,y in zip(a,b))
def polygon(box):
    x,y,w,h=box
    return [(x,y),(x+w,y),(x+w,y+h),(x,y+h)]
def edges(points):
    return zip(points,points[1:]+points[:1])
def stroke(width):
    return f'(stroke (width {width}) (type default))'
def font(size,width=.15):
    return f'(effects (font (size {size} {size}) (thickness {width})))'
def line(a,b,layer,width=.05,kind='gr_line'):
    return f'({kind} (start {xy(a)}) (end {xy(b)}) {stroke(width)} (layer "{layer}"))'

# pad number, signal, local XY, copper size XY, drill (zero for SMT).
# Module bottom-view data have already been translated to component top view.
parts = {
 'U1':('XIAO-Sense','XIAO-nRF52840-Sense',LAYOUT['module'],[
     ('1','PTT',(7.62,-8.89),(1.5,2.25),0),('12','VREF',(2.54,8.89),(1.5,2.25),0),
     ('13','GND',(5.08,8.89),(1.5,2.25),0),('14','VBUS',(7.62,8.89),(1.5,2.25),0),
     ('B+','VBAT',(.3175,-4.445),(1.016,2.032),.55)],(-10.48,-8.89,20.96,17.78)),
 'SW1':('SKRP','SKRPACE010',LAYOUT['switch'],[
     (str(i+1),'PTT' if i<2 else 'GND',(x,y),(1.05,.65),0)
     for i,(x,y) in enumerate([(-2.075,-1.075),(2.075,-1.075),(-2.075,1.075),(2.075,1.075)])],(-2.1,-1.6,4.2,3.2)),
 'D1':('SOD-323','PESD5V0S1BA,115',(29.58,23.72),[
     ('1','GND',(-1.13,0),(.95,.9),0),('2','VBUS',(1.13,0),(.95,.9),0)],(-.85,-.625,1.7,1.25)),
 'J1':('Cell-Wires','Protected 1S cell leads',LAYOUT['cell_pads']['positive'],[
     ('1','VBAT',(0,0),(2,2),.85),('2','GND',(0,-3),(2,2),.85)],(-1.1,-4.1,2.2,5.2)),
 'TP1':('Probe','VREF',(25.84,24.05),[('1','VREF',(0,0),(1.4,1.4),0)],(-.7,-.7,1.4,1.4))}
NETS = {name:i for i,name in enumerate(['','PTT','GND','VBAT','VBUS','VREF'])}
def footprint(ref, attached):
    fp,value,origin,pads,box=parts[ref]
    location=f'(at {xy(origin)}) (path "/{uid(ref)}")' if attached else ''
    name=f'{LIB}:{fp}' if attached else fp
    lines=[f'(footprint "{name}" (version 20240108) (generator pcbnew) (layer "F.Cu") {location}',
        f'(property "Reference" "{ref if attached else "REF**"}" (at 0 0) (layer "F.Fab") {font(.8)})',
        f'(property "Value" "{value}" (at 0 2) (layer "F.Fab") {font(.6)})']
    for a,b in edges(polygon(box)): lines.append(line(a,b,'F.Fab',.1,'fp_line'))
    xmin,ymin,w,h=box
    lowx,lowy=xmin,ymin
    highx,highy=xmin+w,ymin+h
    for num,net,p,sz,drill in pads:
        lowx=min(lowx,p[0]-sz[0]/2); lowy=min(lowy,p[1]-sz[1]/2)
        highx=max(highx,p[0]+sz[0]/2); highy=max(highy,p[1]+sz[1]/2)
        typ=('thru_hole oval' if sz[0]!=sz[1] else 'thru_hole circle') if drill else 'smd rect'
        layers='"*.Cu" "*.Mask"' if drill else '"F.Cu" "F.Paste" "F.Mask"'
        if ref in ('TP1','U1') and not drill:layers='"F.Cu" "F.Mask"'
        conn=f'(net {NETS[net]} "/{net}")' if attached else ''
        hole=f'(drill {drill})' if drill else ''
        lines.append(f'(pad "{num}" {typ} (at {xy(p)}) (size {xy(sz)}) {hole} (layers {layers}) {conn})')
    for a,b in edges(polygon((lowx-.20,lowy-.20,highx-lowx+.40,highy-lowy+.40))):
        lines.append(line(a,b,'F.CrtYd',.05,'fp_line'))
    return '\n'.join(lines+[')'])

def build_board():
    out=['(kicad_pcb (version 20240108) (generator pcbnew) (general (thickness 0.8)) (paper "A4")',
        '(layers (0 "F.Cu" signal) (31 "B.Cu" signal) (35 "F.Paste" user "F.Paste") (36 "B.SilkS" user "B.Silkscreen") (37 "F.SilkS" user "F.Silkscreen") (38 "B.Mask" user) (39 "F.Mask" user) (44 "Edge.Cuts" user) (47 "F.CrtYd" user) (49 "F.Fab" user)) (setup (pad_to_mask_clearance 0))']
    for name,i in NETS.items():out.append(f'(net {i} "{chr(47)+name if name else name}")')
    for ref in parts:out.append(footprint(ref,True))
    x1,y1,x2,y2=LAYOUT['swd_window']
    for shape in (LAYOUT['board'],polygon((x1,y1,x2-x1,y2-y1))):
        for a,b in edges(shape):out.append(line(a,b,'Edge.Cuts'))
    for pos in LAYOUT['holes']:
        out.append(f'(gr_circle (center {xy(pos)}) (end {xy(plus(pos,(1.05,0)))}) {stroke(.05)} (fill none) (layer "Edge.Cuts"))')
    def track(net,points,layer='F.Cu',width=.32):
        for a,b in zip(points,points[1:]):
            out.append(f'(segment (start {xy(a)}) (end {xy(b)}) (width {width}) (layer "{layer}") (net {NETS[net]}))')
    def via(net,pos):
        out.append(f'(via (at {xy(pos)}) (size .75) (drill .35) (layers "F.Cu" "B.Cu") (net {NETS[net]}))')
    track('PTT',[(30.92,3.31),(29.1,5.13),(21.8,5.13),(20.15,6.78),(20.15,21.7),(16.125,25.725),(15.075,25.725),(10.925,25.725)])
    track('GND',[(28.38,21.09),(28.38,23.65),(28.45,23.72),(28.45,24.6),
                 (26.35,26.7),(17.5,26.7),(16.325,27.875),(15.075,27.875),
                 (10.925,27.875),(6.575,27.875),LAYOUT['cell_pads']['negative']])
    track('VBAT',[(23.6175,7.755),(23.6175,9.35)])
    via('VBAT',(23.6175,9.35))
    track('VBAT',[(23.6175,9.35),(21.6,11.3675),(21.6,20.8),(19.1,23.3),(12.4,23.3),(8.5,27.2),(8.5,28.95),LAYOUT['cell_pads']['positive']],'B.Cu',.5)
    track('VBUS',[(30.92,21.09),(30.92,23.51),(30.71,23.72)],width=.5)
    track('VREF',[(25.84,21.09),(25.84,24.05)])
    pts=' '.join(f'(xy {xy(p)})' for p in polygon((12.7,2.85,6.0,18.4)))
    out.append(f'(zone (net 0) (net_name "") (layers "F&B.Cu") (name "Module antenna overhang") (hatch edge .5) (connect_pads (clearance 0)) (min_thickness .25) (keepout (tracks not_allowed) (vias not_allowed) (pads not_allowed) (copperpour not_allowed) (footprints allowed)) (fill (thermal_gap .3) (thermal_bridge_width .3)) (polygon (pts {pts})))')
    for label,p in [('+',(8.75,31.15)),('-',(8.75,28.15)),('VK / A',(22.3,28.8))]:
        out.append(f'(gr_text "{label}" (at {xy(p)}) (layer "F.SilkS") {font(1.1,.20)})')
    return '\n'.join(out+[')'])

def property_(name,value,x,y,hide=False):
    hidden=' (hide yes)' if hide else ''
    return f'(property "{name}" "{value}" (at {xy((x,y))} 0) (effects (font (size 1.27 1.27)){hidden}))'

def lib_symbol(ref, qualify):
    fp,value,origin,pads,_=parts[ref]
    symname=f'{LIB}:{fp}' if qualify else fp
    prefix=''.join(i for i in ref if i.isalpha())
    length=len(pads)*2.54
    out=[f'(symbol "{symname}" (in_bom yes) (on_board yes)',
         property_('Reference',prefix,0,4),property_('Value',value,0,1.5),
         property_('Footprint',f'{LIB}:{fp}',0,0,True),
         f'(symbol "{fp}_0_1" (rectangle (start -10.16 0) (end 10.16 {-length-2.54}) {stroke(.254)} (fill (type background))))',
         f'(symbol "{fp}_1_1"']
    for i,(num,net,*rest) in enumerate(pads):
        out.append(f'(pin passive line (at -12.7 {-2.54*(i+1)} 0) (length 2.54) (name "{net}" (effects (font (size 1 1)))) (number "{num}" (effects (font (size 1 1)))))')
    return '\n'.join(out+['))'])

def build_schematic():
    out=[f'(kicad_sch (version 20231120) (generator eeschema) (uuid {uid("root")}) (paper "A4")',
         '(title_block (title "VoxChord Key / PTT carrier") (rev "A"))',
         '(lib_symbols '+'\n'.join(lib_symbol(ref,True) for ref in parts)+')']
    for ref,origin in zip(parts,[(68.58,50.8),(142.24,50.8),(142.24,96.52),(68.58,96.52),(213.36,50.8)]):
        fp,value,_,pads,_=parts[ref];x,y=origin
        out.extend([f'(symbol (lib_id "{LIB}:{fp}") (at {xy(origin)} 0) (unit 1) (in_bom yes) (on_board yes) (uuid {uid(ref)})',
                property_('Reference',ref,x,y-5.08),property_('Value',value,x,y-2.54),
                property_('Footprint',f'{LIB}:{fp}',x,y,True)])
        for i,(num,*rest) in enumerate(pads):out.append(f'(pin "{num}" (uuid {uid(ref+num)}))')
        out.append(f'(instances (project "{PROJECT}" (path "/{uid("root")}" (reference "{ref}") (unit 1)))))')
        for i,(num,net,*rest) in enumerate(pads):
            yy=y+(i+1)*2.54
            out.append(f'(wire (pts (xy {xy((x-25.4,yy))}) (xy {xy((x-12.7,yy))})) {stroke(0)} (uuid {uid(ref+num+"wire")}))')
            out.append(f'(label "{net}" (at {xy((x-25.4,yy))} 0) (effects (font (size 1.27 1.27)) (justify left bottom)) (uuid {uid(ref+num+"label")}))')
    out.append('(sheet_instances (path "/" (page "1"))) )')
    return '\n'.join(out)

if __name__=='__main__':
    lib=ROOT/f'{LIB}.pretty';lib.mkdir(exist_ok=True)
    for ref,(fp,*_) in parts.items():write(lib/f'{fp}.kicad_mod',footprint(ref,False))
    write(ROOT/f'{LIB}.kicad_sym','(kicad_symbol_lib (version 20231120) (generator kicad_symbol_editor)\n'+'\n'.join(lib_symbol(ref,False) for ref in parts)+')')
    for kind,suffix in [('sym','kicad_sym'),('fp','pretty')]:
        write(ROOT/f'{kind}-lib-table',f'({kind}_lib_table (version 7) (lib (name "{LIB}")(type "KiCad")(uri "${{KIPRJMOD}}/{LIB}.{suffix}")(options "")(descr "")))')
    write(ROOT/f'{PROJECT}.kicad_pcb',build_board())
    write(ROOT/f'{PROJECT}.kicad_sch',build_schematic())
    project={
        'meta':{'filename':PROJECT+'.kicad_pro','version':1},
        'board':{'design_settings':{'rules':{
            'min_track_width':.20,'min_clearance':.20,'min_copper_edge_clearance':.50,
            'min_via_annular_width':.15,'min_via_diameter':.65,'min_through_hole_diameter':.30,
            'min_hole_to_hole':.25,'min_text_height':.80,'min_text_thickness':.15}}},
        'net_settings':{'meta':{'version':3},'classes':[{
            'name':'Default','description':'Two-layer carrier','clearance':.20,
            'track_width':.32,'via_diameter':.75,'via_drill':.35}]}}
    write(ROOT/f'{PROJECT}.kicad_pro',json.dumps(project,indent=2))
