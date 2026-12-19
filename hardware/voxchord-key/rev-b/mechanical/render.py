"""Blender background renderer. blender -b -P render.py -- <scene-stls> <renders>"""
import bpy
import json
from mathutils import Vector
from pathlib import Path
import sys

source,dest=map(Path,sys.argv[sys.argv.index('--')+1:])
dest.mkdir(parents=True,exist_ok=True)
layout=json.loads((Path(__file__).resolve().parents[1]/"layout.json").read_text())
top=layout['case'][2]
bpy.ops.wm.read_factory_settings(use_empty=True)
sc=bpy.context.scene
sc.render.engine='CYCLES'
sc.cycles.samples=32
sc.cycles.use_denoising=True
sc.render.resolution_percentage=100
sc.render.resolution_x=1320
sc.render.resolution_y=1080
sc.render.image_settings.file_format='PNG'
sc.world=bpy.data.worlds.new('Studio')
sc.world.use_nodes=True
sc.world.node_tree.nodes['Background'].inputs[0].default_value=(.73,.76,.82,1)
sc.world.node_tree.nodes['Background'].inputs[1].default_value=.52

def mat(name, color,metal=0,rough=.48):
    m=bpy.data.materials.new(name);m.diffuse_color=(*color,1);m.use_nodes=True
    b=m.node_tree.nodes['Principled BSDF']
    b.inputs['Base Color'].default_value=(*color,1)
    b.inputs['Metallic'].default_value=metal
    b.inputs['Roughness'].default_value=rough
    return m
ivory=mat('Porcelain',(.80,.77,.70))
fog=mat('Warm grey',(.52,.50,.47))
orange=mat('Signal orange',(.98,.134,.018))
steel=mat('Stainless',(.43,.45,.48),.82,.28)
carbon=mat('Graphite',(.036,.04,.041))
pcb=mat('Solder mask',(.05,.18,.13),.12)
foil=mat('Foil',(.56,.58,.59),.7,.30)
lens=mat('Frost',(.66,.76,.65),.16,.26)
materials={'base':fog,'lid':ivory,'keycap':orange,'lightpipe':lens,'carrier':pcb,'radio':carbon,
 'positive':mat('Insulation red',(.55,.04,.02)),'negative':carbon,'usb':steel,'mic':steel,'led':lens,'soc':steel,'antenna':ivory,'switch':carbon,'cell':foil}
objects={}
for p in sorted(source.glob('*.stl')):
    bpy.ops.wm.stl_import(filepath=str(p))
    ob=bpy.context.object;ob.name=p.stem
    ob.data.materials.append(materials.get(p.stem,carbon if p.stem[0] in 'RDU' else steel))
    objects[p.stem]=ob
    bevel=ob.modifiers.new('Tool edge','BEVEL')
    bevel.width=.075 if p.stem in ['base','lid','keycap'] else .035
    bevel.segments=2
    ob.modifiers.new('Face normals','WEIGHTED_NORMAL')

def ink(name,loc,size,bold=False):
    cu=bpy.data.curves.new(name,'FONT');cu.body=name;cu.size=size
    font=Path('/System/Library/Fonts/Supplemental')/('DIN Alternate Bold.ttf' if bold else 'Andale Mono.ttf')
    if font.exists():cu.font=bpy.data.fonts.load(str(font))
    o=bpy.data.objects.new(name,cu);bpy.context.collection.objects.link(o)
    o.location=loc;o.data.materials.append(carbon);o.parent=objects['lid']
ink('VOXCHORD',(4.8,-20.05,top+.008),3.05,True)
ink('KEY',(16.4,-20.05,top+.008),3.05,True)
ink('REV B',(26.8,-20.05,top+.008),1.35)
ink('PTT / 01',(7.0,-14.18,top+.008),1.38)
ink('LINK',(26.77,-11.43,top+.008),1.23)
ink('MIC',(6.98,-27.8,top+.008),1.31)
ink('16K  MONO',(19.76,-28.75,top+.008),1.30)
ink('USB',(2.1,-24.45,top+.008),1.16)
# Silver pouch with protected tab shown in relative location, schematic hardware envelopes.
bpy.ops.mesh.primitive_plane_add(size=420,location=(0,0,-.06))
floor=bpy.context.object;floor.name='Studio surface'
floor.data.materials.append(mat('Studio grey',(.22,.235,.245)))
def light(name,location,energy,size):
    d=bpy.data.lights.new(name,'AREA');d.energy=energy;d.shape='DISK';d.size=size
    o=bpy.data.objects.new(name,d);bpy.context.collection.objects.link(o);o.location=location
    o.rotation_euler=(Vector((18,-18,10))-o.location).to_track_quat('-Z','Y').to_euler()
light('Key',(-28,-52,85),56000,55);light('Rim',(54,24,69),43000,45)
cd=bpy.data.cameras.new('Lens');cam=bpy.data.objects.new('Camera',cd);bpy.context.collection.objects.link(cam)
sc.camera=cam;cd.type='ORTHO';cd.clip_end=800
def render(name,target,offset,scale):
    t=Vector(target);cam.location=t+Vector(offset)
    cam.rotation_euler=(t-cam.location).to_track_quat('-Z','Y').to_euler();cd.ortho_scale=scale
    sc.render.filepath=str(dest/(name+'.png'));bpy.ops.render.render(write_still=True)
render('assembled',(18,-18,6.6),(-55,-83,77),61)
render('face',(18,-18,7.5),(0,-.001,85),51)
# Section through button centre; cut only scene geometry, independent of print exports.
sections=[]
for name,obj in objects.items():
    obj.hide_render=True
    path=source/'section'/(name+'.stl')
    if path.exists():
        bpy.ops.wm.stl_import(filepath=str(path))
        cut=bpy.context.object
        cut.data.materials.append(obj.data.materials[0])
        sections.append(cut)
for o in sc.objects:
    if o.type=='FONT':o.hide_render=True
render('section',(18,-5,6),(-15,-86,22),47)
for o in sections:o.hide_render=True
for o in sc.objects:
    if o.type=='FONT':o.hide_render=False
for obj in objects.values():obj.hide_render=False
for name,obj in objects.items():
    dz={'base':0,'cell':11,'positive':11,'negative':11,'carrier':18,'switch':18,'radio':18,'soc':18,'usb':18,
        'led':18,'mic':18,'antenna':18,'lightpipe':30,'lid':41,'keycap':52,'screw0':56,'screw1':56}.get(name,18)
    obj.location.z+=dz
render('exploded',(18,-18,33),(-62,-110,60),111)
