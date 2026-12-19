"""Compare KiCad pin ordering to an offline cache of the public EasyEDA packages.

Fetch the eight non-passive package JSON documents into a local cache first.
Only the LCSC product number is used in the URL. No project data are sent.
"""
from generate import items,parts,orient,pin
from pathlib import Path
from math import atan2,degrees
import json,sys,csv

def centre(points):
    avg=sum(points)/len(points)
    return [v-avg for v in points]
rows=[['Ref','LCSC','CCW_deg','Pin_count','Fit_deg','Worst_mm','Source']]
for ref,n in items.items():
    if not n or ref[0] in 'RC':continue
    pkg=json.loads((Path(sys.argv[1])/(n+'.json')).read_text())['result']
    assert pkg['lcsc']['number']==n
    pads={}
    for entry in pkg['packageDetail']['dataStr']['shape']:
        t=entry.split('~')
        if t[0]=='PAD':pads[t[8]]=complex(float(t[2]),-float(t[3]))*.254
    assert set(pads)=={p[0] for p in parts[ref][3]}
    a=centre(list(pads.values()))
    b=centre([complex(*pin(ref,k)).conjugate() for k in pads])
    cross=sum(x.conjugate()*y for x,y in zip(a,b))
    angle=degrees(atan2(cross.imag,cross.real))%360
    diff=abs((angle-orient[ref]+180)%360-180)
    deviation=max(abs(x*(1j**(orient[ref]//90))-y) for x,y in zip(a,b))
    assert diff<1 and deviation<.25,(ref,diff,deviation)
    rows.append([ref,n,orient[ref],len(a),round(angle,3),round(deviation,3),
                 f'https://easyeda.com/api/products/{n}/components?version=6.4.19'])
with open('fabrication/reports/orientation.csv','w') as f:csv.writer(f,lineterminator='\n').writerows(rows)
