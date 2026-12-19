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
sc.cycles.samples=24
sc.cycles.use_denoising=True
sc.render.resolution_percentage=100
sc.render.resolution_x=1100
sc.render.resolution_y=900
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
    ob.data.materials.append(materials.get(p.stem,steel))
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
ink('VOXCHORD',(11.0,-6.6,top+.008),2.60,True)
ink('KEY',(24.0,-6.6,top+.008),2.60,True)
ink('HOLD / PTT',(6.8,-33.1,top+.008),1.18)
ink('MIC',(8.9,-17.15,top+.008),1.20)
ink('LINK',(24.8,-18.4,top+.008),1.20)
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
render('assembled',(18,-18,6.6),(63,-78,65),61)
render('face',(18,-18,7.5),(0,-.001,85),49)
# Section through button centre; cut only scene geometry, independent of print exports.
bpy.ops.mesh.primitive_cube_add(size=1,location=(18,-52,25))
knife=bpy.context.object;knife.dimensions=(100,50.4,80);bpy.ops.object.transform_apply(location=False,rotation=False,scale=True)
knife.hide_render=True
cuts=[]
for o in objects.values():
    cut=o.modifiers.new('PTT centre plane','BOOLEAN');cut.operation='DIFFERENCE';cut.object=knife;cuts.append((o,cut))
render('section',(18,-21,7),(27,-86,27),54)
for o,c in cuts:o.modifiers.remove(c)
bpy.data.objects.remove(knife,do_unlink=True)
for name,obj in objects.items():
    dz={'base':0,'cell':11,'positive':11,'negative':11,'carrier':18,'switch':18,'radio':25,'soc':25,'usb':25,
        'led':25,'mic':25,'antenna':25,'lightpipe':32,'lid':40,'keycap':51}.get(name,55)
    obj.location.z+=dz
render('exploded',(18,-18,33),(71,-100,45),106)
