"""One-up 74 mm fixture panel. Same physical and CPL datum as the single PCB."""
from generate import *

def frame():
    out=[]
    def path(points):
        for a,b in zip(points,points[1:]):out.append(line(a,b,'Edge.Cuts'))
    def arc(a,b,c):
        out.append(f'(gr_arc (start {xy(a)}) (mid {xy(b)}) (end {xy(c)}) {stroke(.05)} (layer "Edge.Cuts"))')
    def disk(x,y,r,layer):
        out.append(f'(gr_circle (center {x} {y}) (end {x+r-.025} {y}) {stroke(.05)} (fill solid) (layer "{layer}"))')
    path(polygon((-20,-20,74,74))+[(-20,-20)])
    for edge,side in [(0,1),(34,-1)]:
        y=edge+1.5*side
        path([(0,y),(0,edge),(34,edge),(34,y)])
        path([(38,y),(38,edge-4*side),(-4,edge-4*side),(-4,y)])
        for x in [-2,36]:
            arc((x-2,y),(x,y+side*2),(x+2,y))
    for x in [-2,36]:
        for side in [-2,2]:path([(x+side,9.5),(x+side,25.5)])
        arc((x-2,9.5),(x,7.5),(x+2,9.5))
        arc((x-2,25.5),(x,27.5),(x+2,25.5))
    for x,y in [(-12,-12),(-12,46),(46,-12)]:
        disk(x,y,.5,'F.Cu')
        disk(x,y,1.5,'F.Mask')
    holes=[(-16,-16,3),(-16,50,3),(50,-16,3),(50,50,3)]
    holes.extend((x,y+.8*i,.5) for x in [-.60,34.60] for y in [5.5,29.5] for i in range(-2,3))
    out.append('(footprint "PanelHoles" (layer "F.Cu") (at 0 0) (attr board_only exclude_from_pos_files exclude_from_bom)')
    for x,y,d in holes:
        out.append(f'(pad "" np_thru_hole circle (at {x} {y}) (size {d} {d}) (drill {d}) (layers "*.Cu" "*.Mask"))')
    out.append(')')
    out.append(f'(gr_text "VOXCHORD   /   B      1 UP      0.80" (at 17 -11) (layer "F.SilkS") {font(1.35,.22)})')
    return '\n'.join(out)

if __name__=='__main__':
    board=build_board()
    edges1='\n'.join(line(a,b,'Edge.Cuts') for a,b in edges(LAYOUT['board']))
    assert board.count(edges1)==1
    write(ROOT/'Panel.kicad_pcb',board.replace(edges1,frame()))
    write(ROOT/'Panel.kicad_pro',(ROOT/'Key-B.kicad_pro').read_text().replace('Key-B','Panel'))
