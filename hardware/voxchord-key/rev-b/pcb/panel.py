"""One-up 74 mm fixture panel. Same physical and CPL datum as the single PCB."""
from generate import *

def frame():
    out=[]
    def path(points):
        for a,b in zip(points,points[1:]):out.append(line(a,b,'Edge.Cuts'))
    def arc(a,b,c):
        out.append(f'(gr_arc (start {xy(a)}) (mid {xy(b)}) (end {xy(c)}) {stroke(.05)} (layer "Edge.Cuts"))')
    path(polygon((-20,-20,74,74))+[(-20,-20)])
    # Leave the left-hand slot open all the way around the bottom corner.
    # J2 overhangs the board. A tab below the port on the west edge would
    # place its end mill radius under the receptacle.
    path([(0,1.5),(0,0),(34,0),(34,1.5)])
    path([(38,1.5),(38,-4),(-4,-4),(-4,1.5)])
    for x in [-2,36]:
        arc((x-2,1.5),(x,3.5),(x+2,1.5))
        arc((x-2,9.5),(x,7.5),(x+2,9.5))
    path([(0,9.5),(0,34),(6.35,34)])
    path([(-4,9.5),(-4,38),(6.35,38)])
    arc((6.35,34),(8.35,36),(6.35,38))
    path([(14.35,34),(34,34),(34,32.5)])
    path([(14.35,38),(38,38),(38,32.5)])
    arc((14.35,34),(12.35,36),(14.35,38))
    arc((34,32.5),(36,30.5),(38,32.5))
    for x in [34,38]:path([(x,9.5),(x,25.5)])
    arc((34,25.5),(36,27.5),(38,25.5))
    holes=[(-16,-16,3),(-16,50,3),(50,-16,3),(50,50,3)]
    holes.extend((x,y+.8*i,.5) for x,y in [(-.60,5.5),(34.60,5.5),(34.60,29.5)] for i in range(-2,3))
    holes.extend((10.35+.8*i,34.60,.5) for i in range(-2,3))
    out.append('(footprint "PanelHoles" (layer "F.Cu") (at 0 0) (attr board_only exclude_from_pos_files exclude_from_bom)')
    # One copper flash and one solder mask flash per non-pasted fiducial.
    for x,y in [(-12,-12),(-12,46),(46,-12)]:
        out.append(f'(pad "" smd circle (at {x} {y}) (size 1 1) (layers "F.Cu" "F.Mask") (solder_mask_margin 1))')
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
