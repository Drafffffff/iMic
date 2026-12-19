"""Cross-check schematic, exported artwork, top positions, stock and quantities."""
import csv
import itertools
import re
import sys
import xml.etree.ElementTree as ET
from decimal import Decimal
from zipfile import ZipFile, ZIP_DEFLATED
import sexpdata as sx
from shapely.geometry import box, Point, LineString, Polygon
from generate import parts, pin, orient, items, rot, LAYOUT, ROOT, nc

out=ROOT/'fabrication'
work=ROOT/sys.argv[1]
def table(path):
    with path.open() as f:return list(csv.DictReader(f))
def save(path,rows):
    with path.open('w',newline='') as f:csv.writer(f,lineterminator='\n').writerows(rows)

stock={r['LCSC']:r for r in table(ROOT/'stock.csv')}
refs={r for r,c in items.items() if c}
assert set(stock)=={items[r] for r in refs}
trial={r['LCSC']:r for r in table(ROOT/'smt-5.csv')}
assert trial.keys()==stock.keys()
head=['Comment','Designator','Footprint','LCSC Part #']
bom=[head]
prices=[head+['MPN','Qty','SMT unit CNY','Net CNY per board','Net CNY for five',
             'Qty including loss for five','Material CNY for five including loss',
             'SMT stock snapshot','Library','Assembly','SMT URL','Mall display CNY','Mall URL']]
extended=basic=Decimal(0)
subtotal=Decimal(0)
for n,row in stock.items():
    tags=[r for r,c in items.items() if c==n]
    rate=trial[n]
    price=Decimal(rate['Unit CNY'])
    used=int(rate['Usage incl attrition'])
    qty=len(tags)
    assert int(row['SMT_stock'])>=used>=5*qty
    if '扩展' in row['Library']:extended+=price*used
    else:basic+=price*used
    value=parts[tags[0]][1]
    assert all(parts[t][1]==value for t in tags)
    line=[value,','.join(tags),row['Package'],n]
    bom.append(line)
    prices.append(line+[row['MPN'],qty,price,price*qty,price*qty*5,used,price*used,row['SMT_stock'],
                        row['Library'],row['Assembly'],rate['URL'],row['CNY'],row['Supplier']])
    subtotal+=price*qty
save(out/'JLC-BOM.csv',bom)
# The domestic importer counted the English header as a fake part
# named DESIGNATOR. Preserve the standard copy and supply body rows too.
save(out/'JLC-CN-BOM.csv',bom[1:])
save(ROOT/'BOM.csv',prices)
print('Snapshot 2026-12-19. CNY for parts only, single / five:',subtotal,subtotal*5)
assert basic.quantize(Decimal('.01'))==Decimal('11.26')
print('Five incl. loss: basic',basic,'extended',extended,'total',basic+extended)
print('Y1 trial incl. basic + new extended materials, excluding bare PCBs:',Decimal('390.84')+extended)
print('Top placements / unique SKUs / extended:',len(refs),len(stock),sum('扩展' in r['Library'] for r in stock.values()))

expected={(r,p[0]):('/'+p[1] if p[1] else nc(r,p[0])) for r,part in parts.items() for p in part[3]}
nets={(node.get('ref'),node.get('pin')):net.get('name') for net in ET.parse(work/'nets.xml').iter('net') for node in net.iter('node')}
assert expected==nets,expected.items()^nets.items()
print('Schematic pins (including explicit NC):',len(nets))
# Distinct, source-specific checks independent of the netlist writer.
critical={'U1':{'19':'3V3','23':'3V3','27':'VBUS','5':'GND','21':'GND','24':'GND','29':'DM','31':'DP',
                '37':'SWDIO','39':'SWDCLK','33':'PDM_CLK','35':'PDM_DIN','17':'PTT','7':'SENSE'},
          'MK1':dict(zip('123456','3V3 GND PDM_DIN PDM_CLK GND 3V3'.split())),
          'U2':dict(zip('2345','GND VBAT VBUS PROG'.split())),
          'U3':dict(zip('123','GND 3V3 VBAT'.split())),
          'D2':dict(zip('1234','KR 3V3 KG KB'.split())),
          'J2':{'A5':'CC1','B5':'CC2','A6':'DP','B6':'DP','A7':'DM','B7':'DM'}}
for r,pins in critical.items():
    for num,net in pins.items():assert nets[r,num]=='/'+net
assert all(nets['U1',n].startswith('unconnected-') for n in ['11','13','25'])
def children(node,name):return [p for p in node if type(p)==list and str(p[0])==name]
def child(node,name):return children(node,name)[0]
def check_panel(b):
    """Polygonize the actual slot contours, including the end mill arcs."""
    from shapely.ops import polygonize
    from math import pi,cos,sin
    curves=[]
    for kind in ['gr_line','gr_arc']:
        for item in children(b,kind):
            if child(item,'layer')[1]!='Edge.Cuts':continue
            a,z=[complex(*child(item,key)[1:3]) for key in ('start','end')]
            pts=[a,z]
            if kind=='gr_arc':
                m=complex(*child(item,'mid')[1:3])
                c=(a+z)/2
                # All routed slot ends are semicircles.
                assert abs(abs(a-c)-2)<.001 and abs(abs(m-c)-2)<.001
                assert abs(((m-c)/(a-c)).real)<.001
                pts[1:1]=[c+(a-c)*cos(i*pi/96)+(m-c)*sin(i*pi/96) for i in range(1,96)]
            curves.append(LineString([(v.real,v.imag) for v in pts]))
    regions=list(polygonize(curves))
    assert len(regions)==5
    panel=next(g for g in regions if g.contains(Point(17,17)))
    assert len(panel.interiors)==4
    frame=panel.difference(box(0,0,34,34))
    # Body rectangles are relative to the package centre, not the pad centroid.
    centre=parts['J2'][2]
    w,h=map(abs,rot(parts['J2'][4][2:],orient['J2']))
    x,y=centre
    connector=box(x-w/2,y-h/2,x+w/2,y+h/2)
    clearance=connector.distance(frame)
    assert clearance>2, f'USB shell to panel clearance {clearance} mm'
    print(f'J2 to 1-up frame {clearance:.3f} mm. Four closed routed slots.')

ko=box(13.1,30.55,28.9,34)
pads={}
for r,p in parts.items():
    for num,net,_,size,hole in p[3]:
        x,y=pin(r,num)
        w,h=map(abs,rot(size,orient[r]))
        g=box(x-w/2,y-h/2,x+w/2,y+h/2)
        assert not g.intersects(ko)
        if r in refs and not hole:pads[r,num]=g
pitch=min(a.distance(b) for a,b in itertools.combinations(pads.values(),2))
assert pitch>=.1999
print(f'Closest SMT pad gap {pitch:.3f} mm. Top paste apertures {len(pads)}.')
for board in ['Key-B','Panel']:
    b=sx.loads((ROOT/(board+'.kicad_pcb')).read_text())
    if board=='Panel':check_panel(b)
    tracks=children(b,'segment')
    vias=children(b,'via')
    assert min(child(t,'width')[1] for t in tracks)>=.16
    for t in tracks:
        seg=LineString([child(t,k)[1:] for k in ('start','end')])
        assert seg.distance(ko)>child(t,'width')[1]/2
    for v in vias:
        point=Point(child(v,'at')[1:])
        assert child(v,'size')[1]>=.60 and child(v,'drill')[1]==.30
        assert point.distance(ko)>.30
        assert min(point.distance(g) for g in pads.values())>=.29999
    zones=children(b,'zone')
    assert len(zones)==3 and any(children(z,'keepout') for z in zones)
    planes={}
    for z in zones:
        for fill in children(z,'filled_polygon'):
            layer=child(fill,'layer')[1]
            g=Polygon([xy[1:] for xy in children(child(fill,'pts'),'xy')]).buffer(0)
            assert g.intersection(ko).area<1e-6
            planes[layer]=planes.get(layer,0)+g.area
    assert planes['B.Cu']>900 and planes['F.Cu']>700
    print(board,len(tracks),'tracks,',len(vias),'vias. Ground fill mm2', {k:round(v,2) for k,v in planes.items()})
    rows=table(out/(board+'-POS.csv'))
    assert len(rows)==len(refs) and {r['Ref'] for r in rows}==refs
    cpl=[['Designator','Mid X','Mid Y','Layer','Rotation']]
    for row in rows:
        tag=row['Ref']
        x,y=parts[tag][2]
        assert (float(row['PosX']),float(row['PosY']))==(x,-y)
        assert float(row['Rot'])%360==orient[tag] and row['Side']=='top'
        # JLC DFM inserts these packages at the EasyEDA pad origin. Keep
        # POS untouched. E73.26 is -4.415 mm from origin in the library,
        # USB rear anchors are +1.706 mm in X after rotation.
        if tag=='U1':y=pin(tag,26)[1]+4.415
        if tag=='J2':x=pin(tag,1)[0]-1.706
        cpl.append([tag,f'{x:.6f}',f'{-y:.6f}','Top',orient[tag]])
    assert {r[0]:r[1:3] for r in cpl if r[0] in ('J2','U1')}=={
        'U1':['21.000000','-23.015000'],'J2':['4.084000','-22.650000']}
    if board=='Key-B':save(out/'JLC-CPL.csv',cpl)
    else:assert rows==table(out/'Key-B-POS.csv')
    fab=work/board
    paste=next(fab.glob('*.gtp')).read_text()
    dots=re.findall(r'X(-?\d+)Y(-?\d+)D03',paste)
    assert len(dots)==len(pads)
    assert {(int(x),-int(y)) for x,y in dots}=={tuple(round(k*1e6) for k in pin(*p)) for p in pads}
    assert next(fab.glob('*-PTH.drl')).read_text().count('G85')==4
    drills=next(fab.glob('*-NPTH.drl')).read_text()
    assert 'NonPlated,1,2,NPTH' in drills and 'C0.600' in drills
    assert 'X5.29Y-19.76' in drills and 'X5.29Y-25.54' in drills
    holes=re.findall('^X',drills,re.M)
    assert len(holes)==(26 if board=='Panel' else 2)
    plated=next(fab.glob('*-PTH.drl')).read_text()
    assert 'Plated,1,2,PTH' in plated and 'C0.800' in plated
    if board=='Panel':
        mask=next(fab.glob('*.gts')).read_text()
        assert 'C,3.000000*%' in mask
        for x,y in [(-12,12),(-12,-46),(46,12)]:
            assert mask.count(f'X{x*1000000}Y{y*1000000}D03*')==1
        assert 'C0.500' in drills and 'C3.000' in drills
    print(board,'NPTH holes',len(holes),'separate from plated USB slots')
    files=sorted(p for p in fab.iterdir() if p.suffix!='.gbrjob')
    assert len(files)==9 and not any(p.suffix=='.gbp' for p in files)
    zipfile=out/(board+'-Gerber.zip')
    with ZipFile(zipfile,'w',ZIP_DEFLATED) as archive:
        for p in files:archive.write(p,p.name)
    with ZipFile(zipfile) as archive:assert archive.testzip() is None
    print(board,'top POS / pasted pad centres / USB slots / ZIP CRC passed.')
