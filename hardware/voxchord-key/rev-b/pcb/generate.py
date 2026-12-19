"""Generate the Rev B board, its footprints and matching schematic. Python 3.10+."""
import json
from pathlib import Path
from uuid import NAMESPACE_URL, uuid5

ROOT = Path(__file__).resolve().parent
LAYOUT = dict(board= [[0,0],[34,0],[34,34],[0,34]], holes=[[2.45,2.25],[31.6,31.55]],
              case=[37,37,11.95], keepout=[13.1,30.55,15.8,3.45])
PROJECT = "Key-B"
LIB = "VoxChord"
def uid(name):
    return str(uuid5(NAMESPACE_URL, "urn:voxchord:key:v2:" + str(name)))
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

# xy in mm, origin at the upper left of the finished board, +y down.
# Rotation is CCW from the documented EasyEDA top view.
parts={}
orient={}
pins={}
items={}
heights={}
def add(ref,fp,val,c,x,y,w,h,z,pads,deg=0):
    orient[ref]=deg
    items[ref]=c
    heights[ref]=z
    pp=[]
    pins[ref]={}
    for num,label,net,a,b,u,v,*hole in pads:
        pins[ref][str(num)]=label
        pp.append((str(num),net,(a,b),(u,v),hole[0] if hole else 0))
    parts[ref]=(fp,val,(x,y),pp,(-w/2,-h/2,w,h))

padnames='P1.11 P1.10 P0.03 AIN4 GND P1.13 AIN0 AIN5 AIN7 AIN6 XL1 P0.26 XL2 P0.06 AIN3 P0.08 P1.09 AIN2 VCC P0.12 GND P0.07 VDDH GND DCCH RESET VBUS P0.15 D- P0.17 D+ P0.20 P0.13 P0.22 P0.24 P1.00 SWDIO P1.02 SWDCLK P1.04 NFC1 P1.06 NFC2'.split()
used={1:'DFU',5:'GND',7:'SENSE',8:'RED',9:'GREEN',10:'BLUE',17:'PTT',19:'3V3',
      21:'GND',23:'3V3',24:'GND',26:'RESET',27:'VBUS',29:'DM',31:'DP',
      33:'PDM_CLK',35:'PDM_DIN',37:'SWDIO',39:'SWDCLK'}
pp=[]
for n,label in enumerate(padnames,1):
    w=h=.90
    if n<=10:
        a,b,w=6.5,-6.40+(10-n)*1.27,2
    elif n<=25:
        a=(18-n)*.635
        b=-9 if n%2 else -6.9
        if n%2:h=2
    elif n in (26,27) or n%2:
        a,b,w=-6.5,-6.4+(0 if n==26 else (n-25)//2)*1.27,2
    else:
        a,b=-4.4,-4.495+(n-28)*.635
    # E73 bottom edge contacts extend 1.00 mm under the module. Give
    # all three castellated rows 0.10 mm of heel allowance without
    # moving their outer edges, the shield or the placement datum.
    if w==2:
        a+=.05 if a<0 else -.05
        w+=.10
    elif h==2:
        b+=.05
        h+=.10
    pp.append((n,label,used.get(n,''),a,b,w,h))
add('U1','E73','E73-2G4M08S1C','C356849',21,25,13,18,3.15,pp)
add('U2','SOT23-5','TP4054-42-SOT25R','C32574',5.6,13.85,3,2.8,1.3,[
    (1,'CHRG','',-.95,1.15,.5,1.15),(2,'GND','GND',0,1.15,.5,1.15),
    (3,'BAT','VBAT',.95,1.15,.5,1.15),(4,'VCC','VBUS',.95,-1.15,.5,1.15),
    (5,'PROG','PROG',-.95,-1.15,.5,1.15)],180)
add('U3','SOT23','XC6206P332MR-G','C5446',17.75,11.5,2.8,3,1.3,[
    (1,'VSS','GND',1.235,.95,1.07,.6),(2,'VOUT','3V3',1.235,-.95,1.07,.6),
    (3,'VIN','VBAT',-1.235,0,1.07,.6)])
add('D1','SOT23-6','USBLC6-2SC6','C7519',9.85,22.65,3,2.8,1.45,[
    (n,label,net,x,y,.53,1.07) for n,label,net,x,y in [
    (1,'IO1','DM',-.95,1.15),(2,'GND','GND',0,1.15),(3,'IO2','DP',.95,1.15),
    (4,'IO2','DP',.95,-1.15),(5,'VBUS','VBUS',0,-1.15),(6,'IO1','DM',-.95,-1.15)]],270)
add('D2','XL1615','XL-1615RGBC-RF','C965840',30.95,9.55,1.6,1.5,.65,[
    (1,'R-','KR',.625,.475,.45,.65),(2,'A','3V3',.625,-.475,.45,.65),
    (3,'G-','KG',-.625,.475,.45,.65),(4,'B-','KB',-.625,-.475,.45,.65)])
add('SW1','SKRP','SKRPACE010','C139797',11.5,6.8,4.2,3.2,2.5,[
    (i+1,'NO' if i<2 else 'COM','PTT' if i<2 else 'GND',x,y,1.05,.65)
    for i,(x,y) in enumerate([(-2.075,-1.075),(2.075,-1.075),(-2.075,1.075),(2.075,1.075)])])
add('MK1','MSM261','MSM261DGT003','C48227730',6.65,30.28,2,4,1.15,[
    (n,name,net,x,y,.57,.64) for n,name,net,x,y in [
    (1,'VDD','3V3',.585,.94),(2,'GND','GND',.585,0),(3,'DATA','PDM_DIN',.585,-.94),
    (4,'CLK','PDM_CLK',-.585,-.94),(5,'GND','GND',-.585,0),(6,'SEL','3V3',-.585,.94)]])
# USB datum is the body centre. Shell tabs are plated slots; guide pins are NPTH.
usb=[]
for num,net,x in [('A1B12','GND',-3.2),('A4B9','VBUS',-2.4),('B8','',-1.75),('A5','CC1',-1.25),
                  ('B7','DM',-.75),('A6','DP',-.25),('A7','DM',.25),('B6','DP',.75),
                  ('A8','',1.25),('B5','CC2',1.75),('B4A9','VBUS',2.4),('B1A12','GND',3.2)]:
    usb.append((num,net or 'SBU','' if not net else net,x,-3.675,.6 if abs(x)>2 else .3,1.14))
for num,x,y,slot in [(1,4.325,5.79,1.7),(2,4.325,1.61,1.4),(3,-4.325,1.61,1.4),(4,-4.325,5.79,1.7)]:
    usb.append((num,'SHIELD','GND',x,2.685-y,1.20,slot+.5,(.80,slot)))
add('J2','TypeC','TYPE-C-31-M-12','C165948',2.685,22.65,8.94,7.35,3.28,usb,270)
add('J1','Battery','Protected 1S leads','',29.9,2.35,5.2,2.2,1,[
    (1,'BAT+','VBAT',-1.6,0,2.1,2.1,1),(2,'BAT-','GND',1.6,0,2.1,2.1,1)])
for i,(n,x,y) in enumerate([('SWDIO',12,26.55),('SWDCLK',12,28.55),('GND',12,30.55),
                             ('3V3',12,32.55),('RESET',12.45,17.65),('DFU',29.4,29.5)]):
    add(f'TP{i+1}','Probe',n,'',x,y,1.25,1.25,0,[(1,'TP',n,0,0,1.25,1.25)])
def rc(ref,value,x,y,d,a,b='GND'):
    c={'100n':'C14663','1u':'C15849','4u7':'C19666','1M':'C22935','1k':'C21190','5k1':'C23186','10k':'C25804'}[value]
    add(ref,ref[0]+'0603',value,c,x,y,1.6,.8,.95,[(1,'1',a,-.75,0,.8,.88),(2,'2',b,.75,0,.8,.88)],d)
rc('R1','5k1',9.33,18.65,0,'CC1')
rc('R2','5k1',9,25.45,0,'CC2')
rc('R3','10k',8.4,15.3,90,'PROG','RSET')
rc('R4','10k',8.4,12.4,90,'RSET')
rc('R5','1M',32.4,19.9,270,'VBAT','SENSE')
rc('R6','1M',31.05,22.65,180,'SENSE')
rc('R7','1k',32.55,13.1,270,'KR','RED')
rc('R8','1k',30.95,13.1,270,'KG','GREEN')
rc('R9','1k',29.35,13.1,270,'KB','BLUE')
rc('C1','4u7',11.95,19.95,180,'VBUS')
rc('C2','100n',20.4,13.7,0,'3V3')
rc('C3','4u7',17.1,13.7,180,'3V3')
rc('C4','4u7',14.5,11.6,90,'VBAT')
rc('C5','1u',2.5,14.95,180,'VBUS')
rc('C6','100n',31.05,24.1,180,'SENSE')
rc('C7','100n',19.8,7.1,270,'PTT')
rc('C8','100n',6.65,33.05,0,'3V3')
rc('C9','4u7',4.15,31.85,270,'3V3')
rc('C10','4u7',2.65,31.85,270,'3V3')
rc('C11','1u',1.15,31.85,270,'3V3')
NETS={n:i for i,n in enumerate(['']+sorted({r[1] for p in parts.values() for r in p[3] if r[1]}))}
def rot(pt,d):
    x,y=pt
    return [(x,y),(y,-x),(-x,-y),(-y,x)][d//90]
def pin(ref,num=1):
    return plus(parts[ref][2],rot(next(p[2] for p in parts[ref][3] if p[0]==str(num)),orient[ref]))

def nc(ref,num):
    return f'unconnected-({ref}-{pins[ref][num]}-Pad{num})'
for ref,p in parts.items():
    for num,net,*rest in p[3]:
        if not net:NETS[nc(ref,num)]=len(NETS)
def full(net):
    return net if not net or net.startswith('unconnected-') else '/'+net
def footprint(ref, attached):
    fp,value,origin,pads,box=parts[ref]
    angle=orient[ref] if attached else 0
    location=f'(at {xy(origin)} {angle}) (path "/{uid(ref)}")' if attached else ''
    name=f'{LIB}:{fp}' if attached else fp
    lines=[f'(footprint "{name}" (version 20240108) (generator pcbnew) (layer "F.Cu") {location}',
        f'(property "Reference" "{ref if attached else "REF**"}" (at 0 0) (layer "F.Fab") {font(.8)})',
        f'(property "Value" "{value}" (at 0 2) (layer "F.Fab") {font(.6)})']
    for a,b in edges(polygon(box)): lines.append(line(a,b,'F.Fab',.1,'fp_line'))
    xmin,ymin,w,h=box
    lowx,lowy=xmin,ymin
    highx,highy=xmin+w,ymin+h
    if ref=='J2':
        for x in [-2.89,2.89]:
            lines.append(f'(pad "" np_thru_hole circle (at {x} -2.605 {angle}) (size .6 .6) (drill .6) (layers "*.Cu" "*.Mask"))')
    if ref.startswith('TP') or ref=='J1':
        lines.append('(attr exclude_from_pos_files)')
    else:
        lines.append('(attr smd)')
    for num,net,p,sz,drill in pads:
        lowx=min(lowx,p[0]-sz[0]/2); lowy=min(lowy,p[1]-sz[1]/2)
        highx=max(highx,p[0]+sz[0]/2); highy=max(highy,p[1]+sz[1]/2)
        typ=('thru_hole oval' if sz[0]!=sz[1] else 'thru_hole circle') if drill else 'smd rect'
        layers='"*.Cu" "*.Mask"' if drill else '"F.Cu" "F.Paste" "F.Mask"'
        if ref.startswith('TP') and not drill:layers='"F.Cu" "F.Mask"'
        net=net or nc(ref,num)
        conn=f'(net {NETS[net]} "{full(net)}")' if attached else ''
        hole=f'(drill {drill})' if drill else ''
        if isinstance(drill,tuple):hole=f'(drill oval {xy(drill)})'
        lines.append(f'(pad "{num}" {typ} (at {xy(p)} {angle}) (size {xy(sz)}) {hole} (layers {layers}) {conn})')
    for a,b in edges(polygon((lowx-.12,lowy-.12,highx-lowx+.24,highy-lowy+.24))):
        lines.append(line(a,b,'F.CrtYd',.05,'fp_line'))
    return '\n'.join(lines+[')'])

def build_board():
    out=['(kicad_pcb (version 20240108) (generator pcbnew) (general (thickness 0.8)) (paper "A4")',
        '(layers (0 "F.Cu" signal) (31 "B.Cu" signal) (35 "F.Paste" user "F.Paste") (36 "B.SilkS" user "B.Silkscreen") (37 "F.SilkS" user "F.Silkscreen") (38 "B.Mask" user) (39 "F.Mask" user) (44 "Edge.Cuts" user) (47 "F.CrtYd" user) (49 "F.Fab" user)) (setup (pad_to_mask_clearance 0))']
    for name,i in NETS.items():out.append(f'(net {i} "{full(name)}")')
    for ref in parts:out.append(footprint(ref,True))
    for a,b in edges(LAYOUT['board']):out.append(line(a,b,'Edge.Cuts'))
    for pos in LAYOUT['holes']:
        out.append(f'(gr_circle (center {xy(pos)}) (end {xy(plus(pos,(1.18,0)))}) {stroke(.05)} (fill none) (layer "Edge.Cuts"))')
    def draw(net,*points,w=.25,l='F.Cu'):
        for a,b in zip(points,points[1:]):
            out.append(f'(segment (start {xy(a)}) (end {xy(b)}) (width {w}) (layer "{l}") (net {NETS[net]}))')
    def via(net,x,y):
        out.append(f'(via (at {x} {y}) (size .60) (drill .30) (layers "F.Cu" "B.Cu") (net {NETS[net]}))')
        return (x,y)
    def back(net,*pts,w=.3):draw(net,*pts,w=w,l='B.Cu')
    def u(n):return pin('U1',n)
    def j(n):return pin('J2',n)
    def e(n):return pin('D1',n)
    # Full speed data, both plug orientations, straight through the ESD array.
    draw('DM',j('A7'),(7.10,22.9),(7.21,22.79),(7.21,22.01),(7.1,21.9),j('B7'),w=.16)
    draw('DM',(7.1,21.9),(7.3,21.7),e(1),e(6),(11.8,21.7),(12.36,21.14),u(29),w=.21)
    draw('DP',j('A6'),(5.48,22.4),(5.22,22.66),(5.22,23.14),(5.48,23.4),j('B6'),
         (7.7,23.4),(7.9,23.6),e(3),e(4),(11.8,23.6),(12.99,22.41),u(31),w=.21)
    draw('GND',e(2),via('GND',7.81,22.65),w=.2)
    draw('VBUS',e(5),via('VBUS',10.02,22.65),w=.28)
    back('VBUS',(10.02,22.65),(10.02,21.66),(9.4,21.04),(9.4,20.1),(8.3,19), (7.7,19),w=.32)
    draw('CC1',j('A5'),(7.03,21.4),(8.58,19.85),pin('R1'),w=.18)
    draw('CC2',j('B5'),(7.2,24.4),pin('R2'),w=.18)
    draw('VBUS',j('A4B9'),(7.25,20.25),(7.7,19.8),via('VBUS',7.7,19),w=.34)
    draw('VBUS',j('B4A9'),(5.84,25.05),(5.57,24.78),(4.8,24.78),(4.4,24.3),(4.4,21),(4.8,20.52),(5.57,20.52),(5.84,20.25),j('A4B9'),w=.235)
    draw('VBUS',(7.7,19),(7.7,17.7),(6.65,16.65),(5.15,16.65),(4.65,16.15),pin('U2',4),pin('C5'),w=.37)
    draw('VBUS',(7.7,17.7),(7.7,17.5),(8.05,17.15),(10.3,17.15),(10.9,17.75),
         (10.9,18.4),(11.7,19.2),(11.95,19.2),pin('C1'),u(27),w=.27)
    draw('RESET',pin('TP5'),(13.4,18.6),u(26))
    draw('PROG',pin('U2',5),(6.55,15.6),(7,16.05),pin('R3'))
    draw('RSET',pin('R3',2),pin('R4'))
    draw('VBAT',pin('U2',3),(4.65,11.95),(6,10.6),(10.85,10.6),(12.6,12.35),
         pin('C4'),(15.665,12.35),pin('U3',3),w=.42)
    back('VBAT',pin('J1'),(24,2.35),(15.2,11.15),via('VBAT',15.4,11.6),w=.42)
    draw('VBAT',(15.4,11.6),(15.4,12.35),w=.36)
    back('VBAT',pin('J1'),(28.3,4.5),(32.5,8.7),(32.5,17.4),via('VBAT',32.4,17.5))
    draw('VBAT',(32.4,17.5),pin('R5'))
    draw('3V3',pin('U3',2),(19.65,11.215),(20,11.565),(20,13.35),pin('C2'),(19.65,14.3),(20.365,15.015),u(19),w=.38)
    draw('3V3',pin('C2'),pin('C3'),u(23),w=.38)
    draw('GND',u(24),via('GND',17.19,19.15),w=.35)
    draw('GND',u(21),via('GND',19.02,14.62),w=.26)
    draw('3V3',(19.65,11.215),via('3V3',20.35,11.215),w=.36)
    back('3V3',(20.35,11.215),(21.565,10),(28,10),via('3V3',30,8),w=.32)
    draw('3V3',(30,8),(31,8),(31.575,8.575),pin('D2',2),w=.24)
    back('3V3',(20.35,11.215),(17.865,13.7),(12,13.7),(10.1,15.6),(4.5,15.6),
         (3.25,16.85),(3.25,28.8),(4.15,29.7),via('3V3',4.15,30.25),w=.36)
    draw('3V3',(4.15,30.25),pin('C9'),pin('C10'),pin('C11'),w=.32)
    draw('3V3',pin('C9'),(4.54,31.49),pin('MK1',6),pin('MK1'),(8.2,31.49),(9.26,32.55),pin('TP4'),w=.31)
    draw('3V3',pin('MK1',6),(5.9,31.655),pin('C8'),w=.31)
    draw('PTT',pin('SW1'),pin('SW1',2),(19.175,5.725),pin('C7'),(20.75,6.35),
         (22.35,7.95),(22.35,14.1),(21.635,14.815),u(17))
    draw('GND',pin('SW1',3),pin('SW1',4))
    draw('SENSE',pin('R5',2),(32.4,22.05),pin('R6'),pin('C6'),(31.8,24.85),(31.4,25.25),(29.55,25.25),(29.05,24.75),(29.05,23.1),(28.6,22.65),(28.05,22.41),u(7))
    draw('RED',u(8),(28.9,21.14),(31.3,18.74),(31.3,15.1),pin('R7',2),w=.19)
    draw('GREEN',u(9),(28.9,19.87),(30.55,18.22),(30.55,14.25),pin('R8',2),w=.19)
    draw('BLUE',u(10),(28.9,18.6),(29.35,18.15),pin('R9',2),w=.19)
    draw('KR',pin('D2',1),(31.575,10.75),(32.55,11.725),pin('R7'))
    draw('KG',pin('D2',3),(30.325,11.1),(30.95,11.725),pin('R8'))
    draw('KB',pin('D2',4),(29.85,9.075),(29.35,9.575),pin('R9'))
    draw('DFU',u(1),(28.92,30.03),pin('TP6'))
    draw('PDM_CLK',u(33),(13.05,23.68),(12.13,24.6),(10.9,24.6),(10.55,24.95),
         (10.55,25.95),(9.7,26.8),(8.1,26.8),(6.065,28.835),pin('MK1',4),w=.19)
    draw('PDM_DIN',u(35),(11.8,24.95),(11,25.75),(11,26.4),(9.85,27.55),(8.1,27.55),
         (7.235,28.415),pin('MK1',3),w=.19)
    draw('SWDIO',u(37),(13,26.22),(12.67,26.55),pin('TP1'))
    draw('SWDCLK',u(39),(13.06,27.49),pin('TP2'))
    for x,y in [(1,11.5),(2,16.2),(4.3,13.95),(5.98,11.76),
                (9.75,17.83),(10.15,20.25),(9.2,26.22),(4,19.22),(4,26.3),
                (5.15,30.1),(8.3,32.98),(9.45,30.55),(13,29.55),(10.4,8.75),
                (18.95,11.57),(20.8,8),(23.25,13.7),(29.35,26.55),
                (4.98,32.7),(25,8.6),(3.6,5.6),(25,28),(4.4,28.35)]:
        via('GND',x,y)

    for layer in ['F.Cu','B.Cu']:
        out.append(f'(zone (net {NETS["GND"]}) (net_name "/GND") (layer "{layer}") (hatch edge .5) (connect_pads yes (clearance .19)) (min_thickness .18) (fill yes (thermal_gap .3) (thermal_bridge_width .3)) (polygon (pts (xy .4 .4) (xy 33.6 .4) (xy 33.6 33.6) (xy .4 33.6))))')
    pts=' '.join(f'(xy {xy(p)})' for p in polygon(LAYOUT['keepout']))
    out.append(f'(zone (net 0) (net_name "") (layers "F&B.Cu") (name "E73 ceramic antenna") (hatch edge .5) (connect_pads (clearance 0)) (min_thickness .25) (keepout (tracks not_allowed) (vias not_allowed) (pads not_allowed) (copperpour not_allowed) (footprints allowed)) (fill (thermal_gap .3) (thermal_bridge_width .3)) (polygon (pts {pts})))')
    for label,p in [('+',(26.25,2.3)),('-',(33.22,2.3)),('VK / B',(22.7,2.35)),('1',(28.2,31.3)),
                    ('RST',(12.4,16.25)),('DFU',(31.74,28.4)),('V',(10.42,32.55)),('G',(10.42,30.55)),
                    ('C',(10.42,28.55)),('I',(10.56,26.55))]:
        out.append(f'(gr_text "{label}" (at {xy(p)}) (layer "F.SilkS") {font(.90,.20)})')
    for x,y in [(28.93,30.65),(7.30,12.65),(19.99,12.4),(8.7,20.84),(32.35,10.0),(7.98,31.22)]:
        out.append(f'(gr_circle (center {x} {y}) (end {x+.14} {y}) {stroke(.20)} (fill solid) (layer "F.SilkS"))')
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
    direction={
        'U1':{'19':'power_in','23':'power_in','21':'power_in','5':'power_in','24':'power_in',
              '27':'power_in','33':'output','35':'input','37':'bidirectional','39':'input',
              '29':'bidirectional','31':'bidirectional','17':'input','7':'input','8':'output',
              '9':'output','10':'output','1':'input','26':'input'},
        'U2':{'1':'open_collector','2':'power_in','4':'power_in'},
        'U3':{'1':'power_in','2':'power_out','3':'power_in'},
        'MK1':{'1':'power_in','2':'power_in','3':'output','4':'input','5':'power_in','6':'input'},
        'J1':{'1':'power_out','2':'power_out'},'J2':{'A4B9':'power_out'}}
    for i,(num,net,*rest) in enumerate(pads):
        role=direction.get(ref,{}).get(num,'passive')
        out.append(f'(pin {role} line (at -12.7 {-2.54*(i+1)} 0) (length 2.54) (name "{pins[ref][num]}" (effects (font (size 1 1)))) (number "{num}" (effects (font (size 1 1)))))')
    return '\n'.join(out+['))'])

def build_schematic():
    out=[f'(kicad_sch (version 20231120) (generator eeschema) (uuid {uid("root")}) (paper "A3")',
         '(title_block (title "VoxChord Key / E73 / PDM / USB / 1S") (rev "B"))',
         '(lib_symbols '+'\n'.join(lib_symbol(ref,True) for ref in reps)+')']
    positions={'U1':(50.8,27.94),'J2':(114.3,27.94),'D1':(177.8,27.94),'R1':(177.8,60.96),'R2':(177.8,81.28),
               'MK1':(241.3,27.94),'SW1':(304.8,27.94),'D2':(368.3,27.94)}
    groups=[['TP1','TP2','TP3','TP4','TP5','TP6'],['C1','J1','U2','R3','R4','C5'],['U3','C4','C3','C2'],
            ['C8','C9','C10','C11'],['C7','R5','R6','C6'],['R7','R8','R9']]
    for i,refs in enumerate(groups):
        for j,ref in enumerate(refs):
            positions[ref]=(50.8+63.5*i, [158.75,93.98,116.84,66.04,66.04,66.04][i]+j*(20.32 if i==0 else 27.94))
    captions=['01    RADIO  /  SWD','02    USB  /  CHARGE','03    ESD  /  3V3',
              '04    PDM  /  MONO','05    KEY  /  ADC','06    RGB  /  CA']
    for i,text in enumerate(captions):
        x=19.05+63.5*i
        out.append(f'(text "{text}" (exclude_from_sim no) (at {x} 16.51 0) (effects (font (size 1.85 1.85)) (justify left bottom)) (uuid {uid(text)}))')
    for i,text in enumerate(['E73 NORMAL MODE    VCC + VDDH  /  LFRC calibrated  /  DCCH open',
                             'PDM    1.28 MHz, ratio 80, falling edge  /  SEL high',
                             'TP4054    R3 + R4 = 20 kOhm  /  50 mA nominal  /  protected 1S required',
                             'STENCIL    Top only  /  U1 antenna towards south  /  J2 mouth west']):
        out.append(f'(text "{text}" (exclude_from_sim no) (at 209.55 {203.2+i*7.62} 0) (effects (font (size 1.52 1.52)) (justify left bottom)) (uuid {uid(text)}))')
    for ref in parts:
        origin=positions[ref]
        fp,value,_,pads,_=parts[ref];x,y=origin
        out.extend([f'(symbol (lib_id "{LIB}:{fp}") (at {xy(origin)} 0) (unit 1) (in_bom yes) (on_board yes) (uuid {uid(ref)})',
                property_('Reference',ref,x,y-5.08),property_('Value',value,x,y-2.54),
                property_('Footprint',f'{LIB}:{fp}',x,y,True)])
        for i,(num,*rest) in enumerate(pads):out.append(f'(pin "{num}" (uuid {uid(ref+num)}))')
        out.append(f'(instances (project "{PROJECT}" (path "/{uid("root")}" (reference "{ref}") (unit 1)))))')
        for i,(num,net,*rest) in enumerate(pads):
            yy=y+(i+1)*2.54
            if not net:
                out.append(f'(no_connect (at {xy((x-12.7,yy))}) (uuid {uid(ref+num+"nc")}))')
                continue
            out.append(f'(wire (pts (xy {xy((x-31.75,yy))}) (xy {xy((x-12.7,yy))})) {stroke(0)} (uuid {uid(ref+num+"wire")}))')
            out.append(f'(label "{net}" (at {xy((x-31.75,yy))} 0) (effects (font (size 1.27 1.27)) (justify left bottom)) (uuid {uid(ref+num+"label")}))')
    out.append('(sheet_instances (path "/" (page "1"))) )')
    return '\n'.join(out)

reps=list({p[0]:r for r,p in parts.items()}.values())
if __name__=='__main__':
    LAYOUT['components']={ref:[*p[2],*map(abs,rot(p[-1][2:],orient[ref])),heights[ref]] for ref,p in parts.items()}
    write(ROOT.parent/'layout.json',json.dumps(LAYOUT,indent=2))
    lib=ROOT/f'{LIB}.pretty';lib.mkdir(exist_ok=True)
    for ref in reps:
        fp=parts[ref][0]
        write(lib/f'{fp}.kicad_mod',footprint(ref,False))
    write(ROOT/f'{LIB}.kicad_sym','(kicad_symbol_lib (version 20231120) (generator kicad_symbol_editor)\n'+'\n'.join(lib_symbol(ref,False) for ref in reps)+')')
    for kind,suffix in [('sym','kicad_sym'),('fp','pretty')]:
        write(ROOT/f'{kind}-lib-table',f'({kind}_lib_table (version 7) (lib (name "{LIB}")(type "KiCad")(uri "${{KIPRJMOD}}/{LIB}.{suffix}")(options "")(descr "")))')
    write(ROOT/f'{PROJECT}.kicad_pcb',build_board())
    write(ROOT/f'{PROJECT}.kicad_sch',build_schematic())
    project={
        'meta':{'filename':PROJECT+'.kicad_pro','version':1},
        'board':{'design_settings':{'rules':{
            'min_track_width':.16,'min_clearance':.16,'min_copper_edge_clearance':.35,
            'min_via_annular_width':.15,'min_via_diameter':.60,'min_through_hole_diameter':.30,
            'min_hole_to_hole':.25,'min_hole_clearance':.20,'min_text_height':.80,'min_text_thickness':.15}}},
        'net_settings':{'meta':{'version':3},'classes':[{
            'name':'Default','description':'VoxChord Key Rev B','clearance':.16,
            'track_width':.32,'via_diameter':.60,'via_drill':.30}]}}
    write(ROOT/f'{PROJECT}.kicad_pro',json.dumps(project,indent=2))
