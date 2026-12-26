"""Blender background renderer. blender -b -P render.py -- <scene-stls> <renders>"""
import bpy
import json
import os
from mathutils import Matrix, Vector
from math import radians
from pathlib import Path
import sys

source,dest=map(Path,sys.argv[sys.argv.index('--')+1:])
dest.mkdir(parents=True,exist_ok=True)
variant=source/"variant.json"
reinforced=variant.exists() and json.loads(variant.read_text())["process"]=="reinforced"
direct=(source/'tray.stl').exists()
layout=json.loads((Path(__file__).resolve().parents[1]/"layout.json").read_text())
top=layout['case'][2]+(.40 if reinforced else 0)
bpy.ops.wm.read_factory_settings(use_empty=True)
sc=bpy.context.scene
sc.render.engine='CYCLES'
draft=os.environ.get('DRAFT')
sc.cycles.samples=6 if draft else (24 if direct else 48)
sc.view_settings.look='AgX - Medium High Contrast'
sc.cycles.use_denoising=True
sc.render.resolution_percentage=42 if draft else 100
sc.render.resolution_x=2160
sc.render.resolution_y=1800
sc.render.image_settings.file_format='PNG'
sc.world=bpy.data.worlds.new('Studio')
sc.world.use_nodes=True
sc.world.node_tree.nodes['Background'].inputs[0].default_value=(.73,.76,.82,1)
sc.world.node_tree.nodes['Background'].inputs[1].default_value=.32

def mat(name, color,metal=0,rough=.48):
    m=bpy.data.materials.new(name);m.diffuse_color=(*color,1);m.use_nodes=True
    b=m.node_tree.nodes['Principled BSDF']
    b.inputs['Base Color'].default_value=(*color,1)
    b.inputs['Metallic'].default_value=metal
    b.inputs['Roughness'].default_value=rough
    return m
ivory=mat('Porcelain',(.78,.76,.715))
fog=mat('Warm grey',(.42,.415,.40))
orange=mat('Signal orange',(1.0,.112,.006))
steel=mat('Stainless',(.43,.45,.48),.82,.28)
carbon=mat('Graphite',(.013,.015,.017))
pcb=mat('Solder mask',(.05,.18,.13),.12)
foil=mat('Foil',(.56,.58,.59),.7,.30)
lens=mat('8001 satin exit',(.025,.42,.17),.04,.24)
bsdf=lens.node_tree.nodes['Principled BSDF']
bsdf.inputs['Emission Color'].default_value=(.03,1.0,.38,1)
bsdf.inputs['Emission Strength'].default_value=.18
bsdf.inputs['Transmission Weight'].default_value=.42
for m in [ivory,fog,orange]:
    nodes=m.node_tree.nodes
    tex=nodes.new('ShaderNodeTexNoise')
    tex.inputs['Scale'].default_value=22
    coord=nodes.new('ShaderNodeTexCoord')
    bump=nodes.new('ShaderNodeBump')
    bump.inputs['Strength'].default_value=.28
    bump.inputs['Distance'].default_value=.012
    link=m.node_tree.links.new
    link(coord.outputs['Object'],tex.inputs['Vector'])
    link(tex.outputs['Fac'],bump.inputs['Height'])
    link(bump.outputs['Normal'],nodes['Principled BSDF'].inputs['Normal'])
materials={'tray':fog,'gasket':carbon,'base':fog,'lid':ivory,'keycap':orange,'lightpipe':lens,'carrier':pcb,'radio':carbon,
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

def lettering(label,x,y,width,font='Arial Bold.ttf',spacing=1.0):
    # Align by actual ink bounds, independent of typeface bearings.
    cu=bpy.data.curves.new(label,'FONT')
    cu.body=label
    cu.space_character=spacing
    face=Path('/System/Library/Fonts/Supplemental')/font
    if face.exists():cu.font=bpy.data.fonts.load(str(face))
    ob=bpy.data.objects.new(label,cu)
    bpy.context.collection.objects.link(ob)
    bpy.context.view_layer.update()
    scale=width/ob.dimensions.x
    ob.scale=(scale,)*3
    xmax=max(v[0] for v in ob.bound_box)
    mid=(max(v[1] for v in ob.bound_box)+min(v[1] for v in ob.bound_box))/2
    ob.location=(x+xmax*scale,-y+mid*scale,top+.005)
    ob.data.materials.append(carbon)
    ob.parent=objects['lid']
    ob.rotation_euler.z=radians(180)

if direct:
    lettering('LINK',25.1,11.05,4.2,spacing=1.10)
    lettering('VOXCHORD',18.85,29.90,13.60)
    lettering('KEY / 01',25.57,27.00,6.88,'Andale Mono.ttf')
    bpy.ops.mesh.primitive_cube_add(size=1,location=(21.45,-27.00,top+.005))
else:
    lettering('LINK',23.20,8.3,4.20,spacing=1.10)
    lettering('VOXCHORD',17.20,29.90,13.60)
    lettering('KEY / 01',23.92,27.00,6.88,'Andale Mono.ttf')
    bpy.ops.mesh.primitive_cube_add(size=1,location=(19.8,-27.00,top+.005))
rule=bpy.context.object
rule.dimensions=(5.2,.12,.008)
rule.parent=objects['lid']
rule.data.materials.append(carbon)
bpy.ops.mesh.primitive_plane_add(size=600,location=(0,0,-.325 if reinforced else -.025))
floor=bpy.context.object
floor.data.materials.append(mat('Studio grey',(.32,.337,.35)))
def light(name,location,energy,size):
    d=bpy.data.lights.new(name,'AREA');d.energy=energy;d.shape='DISK';d.size=size
    o=bpy.data.objects.new(name,d);bpy.context.collection.objects.link(o);o.location=location
    o.rotation_euler=(Vector((18,-18,10))-o.location).to_track_quat('-Z','Y').to_euler()
light('Softbox',(-27,19,74),70000,43)
light('Fill',(54,-48,55),19500,55)
light('Edge',(-40,-56,18),9400,36)
cd=bpy.data.cameras.new('Lens')
cam=bpy.data.objects.new('Camera',cd)
bpy.context.collection.objects.link(cam)
sc.camera=cam
cd.clip_end=900
def render(name,target,offset,scale,perspective=False):
    t=Vector(target)
    cam.location=t+Vector(offset)
    cam.rotation_euler=(t-cam.location).to_track_quat('-Z','Y').to_euler()
    if name=='face':cam.rotation_euler.z=radians(180)
    cd.type='PERSP' if perspective else 'ORTHO'
    cd.ortho_scale=scale
    cd.lens=cd.sensor_width*Vector(offset).length/scale
    sc.render.filepath=str(dest/(name+'.png'))
    bpy.ops.render.render(write_still=True)

render('face',(18.5,-18.5,7.5),(0,0,85),51.5)
render('assembled',(18.5,-18.5,7.5),(-110,110,155.56),63,True)

# Open the lid to expose the integral rim, comb housing and light well.
floor.location.z=-18
for name,obj in objects.items():
    if name=='lid':
        obj.matrix_world=(Matrix.Translation((18.5,-18.5,70)) @
                          Matrix.Rotation(radians(180),4,'X') @
                          Matrix.Translation((-18.5,18.5,-9.45)))
    else:
        obj.location.z+={'base':0,'cell':10,'positive':10,'negative':10,
                         'tray':35,'gasket':28 if direct else 35,'lightpipe':37,'keycap':37,
                         'screw0':-16,'screw1':-16}.get(name,22)
light('Top',(-40,12,116),44000,50)
clear=mat('8001 unlit',(.70,.82,.85),.05,.18)
clear.node_tree.nodes['Principled BSDF'].inputs['Transmission Weight'].default_value=.72
objects['lightpipe'].data.materials[0]=clear
sc.render.resolution_x,sc.render.resolution_y=1620,2400
render('exploded',(18.5,-18.5,28),(-42,-110,53),107)
sc.render.resolution_x,sc.render.resolution_y=2160,1800

# Same scale for all three cuts. The lower right follows the optical axis.
for obj in list(sc.objects):
    if obj.type in ['FONT','MESH']:obj.hide_render=True
bpy.ops.mesh.primitive_plane_add(size=300,location=(18,-3,13),rotation=(radians(90),0,0))
bpy.context.object.data.materials.append(mat('Section ground',(.15,.17,.185)))
light('Section fill',(8,-70,21),34000,42)
objects['lightpipe'].data.materials[0]=lens
cut_face=mat('Sectioned polymer',(.60,.56,.51))
inner=mat('Recess shadow',(.10,.095,.085))
for section,x,z,title in [('ptt',18.5,11,'01   PTT   /   SW1'),
                          ('audio',11.625,0,'02   PDM   /   MK1'),
                          ('light',25.375,0,'03   LED   /   D2' if direct else '03   LINK  /   D2')]:
    for p in sorted((source/section).glob('*.stl')):
        bpy.ops.wm.stl_import(filepath=str(p))
        obj=bpy.context.object
        obj.location=(x,-18,z)
        obj.data.materials.append(objects[p.stem].data.materials[0])
        if p.stem in ['lid','base','tray']:
            obj.data.materials[0]=inner
            obj.data.materials.append(fog if p.stem=='tray' else cut_face)
            for face in obj.data.polygons:
                if face.normal.y<-.999 and abs(face.center.y)<.0001:face.material_index=1
    cu=bpy.data.curves.new(title,'FONT')
    cu.body=title
    cu.size=.92
    face=Path('/System/Library/Fonts/Supplemental/Andale Mono.ttf')
    if face.exists():cu.font=bpy.data.fonts.load(str(face))
    ob=bpy.data.objects.new(title,cu)
    bpy.context.collection.objects.link(ob)
    ob.rotation_euler.x=radians(81)
    ob.location=(x-(13 if section=='ptt' else 6.125),-18,z+3.78)
    ob.data.materials.append(ivory)
render('section',(18.5,-18,14),(0,-100,10),30.5)
