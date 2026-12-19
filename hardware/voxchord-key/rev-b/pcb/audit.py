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
head=['Comment','Designator','Footprint','LCSC Part #']
bom=[head]
prices=[head+['MPN','Qty','Unit CNY','CNY per PCB','CNY for five','SMT stock','Library','Assembly','URL']]
subtotal=Decimal(0)
for n,row in stock.items():
    tags=[r for r,c in items.items() if c==n]
    price=Decimal(row['CNY'])
    qty=len(tags)
    assert int(row['SMT_stock'])>=5*qty
    value=parts[tags[0]][1]
    assert all(parts[t][1]==value for t in tags)
    line=[value,','.join(tags),row['Package'],n]
    bom.append(line)
    prices.append(line+[row['MPN'],qty,price,price*qty,price*qty*5,row['SMT_stock'],
                        row['Library'],row['Assembly'],row['Supplier']])
    subtotal+=price*qty
save(out/'JLC-BOM.csv',bom)
save(ROOT/'BOM.csv',prices)
print('Snapshot 2026-12-19. CNY for parts only, single / five:',subtotal,subtotal*5)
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
        cpl.append([tag,row['PosX'],row['PosY'],'Top',orient[tag]])
    if board=='Key-B':save(out/'JLC-CPL.csv',cpl)
    else:assert rows==table(out/'Key-B-POS.csv')
    fab=work/board
    paste=next(fab.glob('*.gtp')).read_text()
    dots=re.findall(r'X(-?\d+)Y(-?\d+)D03',paste)
    assert len(dots)==len(pads)
    assert {(int(x),-int(y)) for x,y in dots}=={tuple(round(k*1e6) for k in pin(*p)) for p in pads}
    assert next(fab.glob('*-PTH.drl')).read_text().count('G85')==4
    assert 'C0.600' in next(fab.glob('*-NPTH.drl')).read_text()
    files=sorted(p for p in fab.iterdir() if p.suffix!='.gbrjob')
    assert len(files)==9 and not any(p.suffix=='.gbp' for p in files)
    zipfile=out/(board+'-Gerber.zip')
    with ZipFile(zipfile,'w',ZIP_DEFLATED) as archive:
        for p in files:archive.write(p,p.name)
    with ZipFile(zipfile) as archive:assert archive.testzip() is None
    print(board,'top POS / pasted pad centres / USB slots / ZIP CRC passed.')
