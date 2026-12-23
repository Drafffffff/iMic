"""Build an offline, editable Blender concept scene from procedural geometry.

Blender 5.2.3: blender --background --python-exit-code 1 --python create_scene.py -- --draft
No downloaded models, textures, add-ons, or services are used.
"""
import bpy
import math
import random
import sys
from pathlib import Path
from mathutils import Vector, Matrix

ROOT = Path(__file__).resolve().parent
DRAFT = '--draft' in sys.argv
random.seed(1971)
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
bpy.context.preferences.filepaths.save_version = 0
scene.render.engine = 'BLENDER_EEVEE'
scene.render.resolution_x = 2400
scene.render.resolution_y = 1800
scene.render.resolution_percentage = 50 if DRAFT else 100
scene.render.image_settings.file_format = 'PNG'
scene.render.image_settings.color_mode = 'RGB'
scene.render.film_transparent = False
scene.render.fps = 30
scene.eevee.taa_render_samples = 48 if DRAFT else 96
scene.view_settings.view_transform = 'AgX'
scene.view_settings.look = 'AgX - Medium High Contrast'
scene.world = bpy.data.worlds.new('Near-black / deep space')
scene.world.use_nodes = True
scene.world.node_tree.nodes['Background'].inputs['Color'].default_value = (0.006, .012, .024, 1)
scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value = .4

def collection(name):
    c = bpy.data.collections.new(name)
    scene.collection.children.link(c)
    return c

LAND = collection('01 / SIGNAL TOPOGRAPHY')
CORE = collection('02 / LISTENING CORE')
ROUTES = collection('03 / SIGNAL TRAJECTORIES')
BODY = collection('04 / INSTRUMENT BODY')
NOTES = collection('05 / VECTOR ANNOTATIONS')
SPACE = collection('06 / DISTANT SIGNALS')
RIG = collection('07 / CAMERAS AND LIGHT')

def move(obj, coll):
    for old in list(obj.users_collection):
        old.objects.unlink(obj)
    coll.objects.link(obj)
    return obj

def emission(name, rgb, strength):
    m = bpy.data.materials.new(name)
    m.diffuse_color = (*rgb, 1)
    m.use_nodes = True
    n = m.node_tree.nodes
    n.clear()
    e = n.new('ShaderNodeEmission')
    e.inputs['Color'].default_value = (*rgb, 1)
    e.inputs['Strength'].default_value = strength
    o = n.new('ShaderNodeOutputMaterial')
    m.node_tree.links.new(e.outputs[0], o.inputs['Surface'])
    return m

def surface(name, rgb, metallic=.6, roughness=.4):
    m = bpy.data.materials.new(name)
    m.diffuse_color = (*rgb, 1)
    m.use_nodes = True
    p = m.node_tree.nodes.get('Principled BSDF')
    p.inputs['Base Color'].default_value = (*rgb, 1)
    p.inputs['Metallic'].default_value = metallic
    p.inputs['Roughness'].default_value = roughness
    return m

steel = surface('BODY / graphite ceramic', (.018, .026, .032), .75, .34)
under = surface('BODY / obsidian underside', (.006, .009, .014), .5, .47)
land_mat = surface('FIELD / dark mineral', (.004, .010, .015), .25, .7)
white = emission('PHOSPHOR / bone-white', (.62, .78, .83), 2.4)
blue = emission('STRUCTURE / faded cobalt', (.075, .24, .68), 1.65)
blue_dim = emission('STRUCTURE / distant blue', (.05, .13, .32), .65)
grid_mat = emission('STRUCTURE / cadet blue', (.095, .25, .32), .95)
green = emission('SIGNAL / mineral green', (.16, .39, .3), 1.25)
orange = emission('ACTION / ember orange', (1, .16, .018), 4.0)
orange_dim = emission('ACTION / trailing ember', (.62, .075, .01), 1.2)
muted = emission('ANNOTATION / quiet phosphor', (.29, .40, .43), .9)

def paths(name, lines, mat, radius=.008, coll=LAND, cyclic=False):
    data = bpy.data.curves.new(name, 'CURVE')
    data.dimensions = '3D'
    data.resolution_u = 1
    data.bevel_depth = radius
    data.bevel_resolution = 2
    data.resolution_u = 1
    for line in lines:
        spline = data.splines.new('POLY')
        spline.points.add(len(line)-1)
        for p, co in zip(spline.points, line):
            p.co = (*co, 1)
        spline.use_cyclic_u = cyclic
    obj = bpy.data.objects.new(name, data)
    coll.objects.link(obj)
    obj.data.materials.append(mat)
    return obj

def line(name, points, mat, radius=.008, coll=LAND, cyclic=False):
    return paths(name, [points], mat, radius, coll, cyclic)

def box(name, loc, scale, mat, bevel=.06, coll=BODY):
    bpy.ops.mesh.primitive_cube_add(size=1, location=loc)
    ob = move(bpy.context.object, coll)
    ob.name = name
    ob.scale = scale
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    ob.data.materials.append(mat)
    if bevel:
        mod = ob.modifiers.new('Machined edge', 'BEVEL')
        mod.width = bevel
        mod.segments = 3
        ob.modifiers.new('Weighted corner normals', 'WEIGHTED_NORMAL')
    return ob

def sphere(name, loc, radius, mat, coll=CORE, segments=24):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=segments, ring_count=12, radius=radius, location=loc)
    ob = move(bpy.context.object, coll)
    ob.name = name
    ob.data.materials.append(mat)
    for poly in ob.data.polygons:
        poly.use_smooth = True
    return ob

def ring_points(center, radius, rotation=None, start=0, end=math.tau, count=160):
    rot = rotation or Matrix.Identity(3)
    return [tuple(Vector(center) + rot @ Vector((radius*math.cos(t), radius*math.sin(t), 0)))
            for t in [start+(end-start)*i/count for i in range(count+1)]]

font_path = ROOT.parent / 'original-phosphor-v2' / 'pixel.ttf'
font = bpy.data.fonts.load(str(font_path))
if hasattr(font, 'pack'):
    font.pack()

def text(name, body, loc, size=.13, mat=muted, rotation=(0,0,0), coll=NOTES):
    d = bpy.data.curves.new(name, 'FONT')
    d.body = body
    d.font = font
    d.size = size
    d.space_character = 1.1
    d.extrude = 0
    d.align_y = 'BOTTOM_BASELINE'
    ob = bpy.data.objects.new(name, d)
    coll.objects.link(ob)
    ob.location = loc
    ob.rotation_euler = rotation
    d.materials.append(mat)
    return ob

# A low, unbranded piece of personal equipment: relief above, machinery below.
box('Floating atlas / main chassis', (0,0,-.55), (11.7,8.0,.40), steel, .16)
box('Floating atlas / recessed lower layer', (0,0,-.84), (10.9,7.3,.20), under, .1)
box('Floating atlas / upper dark field', (0,0,-.31), (11.1,7.5,.13), land_mat, .08)
for x in [-4.9, -4.58, -4.26, 4.26, 4.58, 4.9]:
    box('Underside / heat-exchange rib', (x,0,-.90), (.07,6.8,.12), steel, .015)
line('Chassis / hairline perimeter', [(-5.65,-3.83,-.34),(5.65,-3.83,-.34),(5.65,3.83,-.34),(-5.65,3.83,-.34)], blue_dim,.009,BODY,True)
for x in [-5.5,5.5]:
    for y in [-3.65,3.65]:
        sx,sy = -math.copysign(1,x),-math.copysign(1,y)
        line('Registration / field corner',[(x+sx*.45,y,-.19),(x,y,-.19),(x,y+sy*.45,-.19)],white,.012,NOTES)

def height(x,y):
    hills = 1.60*math.exp(-((x+2.7)**2/2.0+(y-.95)**2/2.5))
    hills += 1.0*math.exp(-((x-3.6)**2/1.4+(y-1.65)**2/1.8))
    hills += .74*math.exp(-((x-2.5)**2/2.4+(y+2.1)**2/.9))
    wave = .20*math.sin(1.5*x+.65*y)+.12*math.sin(2.2*y-.6*x)
    envelope = max(0,1-(abs(x)/5.25)**6)*max(0,1-(abs(y)/3.45)**6)
    return -.13+max(0,envelope)*(hills+wave+.24)

# Real triangulated relief; the grid follows its xyz coordinates.
nx,ny=87,59
xs=[-5.15+10.3*i/(nx-1) for i in range(nx)]
ys=[-3.37+6.74*j/(ny-1) for j in range(ny)]
vertices=[(x,y,height(x,y)) for y in ys for x in xs]
faces=[]
for j in range(ny-1):
    for i in range(nx-1):
        a=j*nx+i
        faces.extend([(a,a+1,a+nx+1),(a,a+nx+1,a+nx)])
mesh=bpy.data.meshes.new('Topography / sampled scalar field')
mesh.from_pydata(vertices,[],faces)
mesh.update()
terrain=bpy.data.objects.new('Topography / opaque relief',mesh)
LAND.objects.link(terrain)
terrain.data.materials.append(land_mat)
for p in mesh.polygons:p.use_smooth=True
grid=[]
for j in range(0,ny,2):grid.append([(x,ys[j],height(x,ys[j])+.012) for x in xs])
for i in range(0,nx,2):grid.append([(xs[i],y,height(xs[i],y)+.012) for y in ys])
paths('Topography / continuous wire lattice',grid,grid_mat,.0055)
# A finer family of contour-like paths appears over the main ridge.
contours=[]
for j in range(17):
    y=-.5+j*.135
    contours.append([(x,y,height(x,y)+.024) for x in [-4.5+k*.035 for k in range(115)]])
paths('Ridge / spectral scan density',contours,blue,.004)

# Scalar readings are sampled from this relief rather than invented telemetry.
for j in range(5):
    for i in range(7):
        x=.1+i*.65;y=-2.85+j*.52
        if (i+j)%3==0:
            z=height(x,y)
            text('Field sample / height',str(round(z*10)),(x,y,z+.036),.082,muted)

# Vertical survey needles and open diamond targets.
for i,(x,y) in enumerate([(-3.25,.70),(-4.45,-1.65),(3.4,1.7),(3.5,-1.8),(-.9,2.7)]):
    h=height(x,y)
    top=h+.60+(i%2)*.25
    line('Survey mast %02d'%i,[(x,y,h),(x,y,top)],green,.006,NOTES)
    d=.09
    line('Survey target %02d'%i,[(x-d,y,top),(x,y-d,top),(x+d,y,top),(x,y+d,top)],white,.008,NOTES,True)
    if i in [0,2]:
        text('Survey coordinate %02d'%i,('%+.1f / %+.1f'%(x,y)),(x+.16,y,top+.03),.105,muted)

# The core is a small astrolabe suspended over the dark valley.
C=Vector((.65,.35,2.85))
rot=Matrix.Rotation(math.radians(71),3,'X') @ Matrix.Rotation(math.radians(-18),3,'Y')
line('Gimbal / graphite outer hoop',ring_points(C,1.72,rot),steel,.085,CORE)
line('Gimbal / inner phosphor rail',ring_points(C,1.63,rot),white,.010,CORE)
line('Gimbal / outer index rail',ring_points(C,1.84,rot,start=.1,end=5.95),blue_dim,.008,CORE)
ticks=[]
for i in range(96):
    t=i*math.tau/96
    length=.17 if i%8==0 else .055
    ticks.append([tuple(C+rot@Vector((r*math.cos(t),r*math.sin(t),0))) for r in [1.81,1.81+length]])
paths('Gimbal / ninety-six index marks',ticks,muted,.006,CORE)
line('Gimbal / active receiving sector',ring_points(C,1.73,rot,start=.62,end=1.32,count=36),orange,.024,CORE)

# An occluding, nearly black seed gives the wire cage a readable silhouette.
seed=sphere('Signal seed / dark interior',C,.91,under)
seed.scale=(.83,.83,1.25)
wire=[]
for j in range(1,12):
    lat=-math.pi/2+math.pi*j/12
    wire.append([tuple(C+Vector((.78*math.cos(lat)*math.cos(t),.78*math.cos(lat)*math.sin(t),1.17*math.sin(lat))))
                 for t in [math.tau*k/120 for k in range(121)]])
for j in range(16):
    lon=math.tau*j/16
    wire.append([tuple(C+Vector((.78*math.cos(t)*math.cos(lon),.78*math.cos(t)*math.sin(lon),1.17*math.sin(t))))
                 for t in [-math.pi/2+math.pi*k/90 for k in range(91)]])
core_wire=paths('Signal seed / meridians and parallels',wire,blue,.006,CORE)
orbitrot=Matrix.Rotation(math.radians(23),3,'Y')@Matrix.Rotation(math.radians(18),3,'X')
line('Signal seed / crossing trajectory',ring_points(C,1.28,orbitrot),green,.008,CORE)
line('Signal seed / incomplete release trajectory',ring_points(C,1.10,Matrix.Rotation(math.radians(48),3,'Y'),start=.8,end=5.2),white,.008,CORE)
sphere('Signal seed / receiving spark',C+Vector((-.06,-.81,.18)),.055,orange)

# Open cradle arms physically connect the instrument and the suspended core.
for sign in [-1,1]:
    p=[(C.x+sign*1.58,C.y,-.2),(C.x+sign*1.58,C.y,.28),
       (C.x+sign*1.20,C.y,1.15),(C.x+sign*1.13,C.y,1.65)]
    line('Cradle / ceramic arm',p,steel,.075,CORE)
    line('Cradle / fine edge',[(x,y-.079,z) for x,y,z in p],muted,.008,CORE)
    box('Cradle / foot',(C.x+sign*1.58,C.y,-.13),(.56,.48,.16),steel,.04,CORE)

# A low receiver on the front-left sends a single warm action path to the core.
receiver=Vector((-3.4,-2.32,.21))
box('Receiver / personal input terminal',receiver,(1.0,.70,.38),steel,.09,BODY)
line('Receiver / slot',[(receiver.x-.30,receiver.y-.36,receiver.z+.08),(receiver.x+.30,receiver.y-.36,receiver.z+.08)],orange,.017,BODY)
beam=[]
for i in range(180):
    t=i/179
    p=receiver.lerp(C+Vector((0,-.74,0)),t)
    p.z+=.55*math.sin(t*math.pi)
    beam.append(tuple(p))
line('Action / receiving trajectory',beam,orange_dim,.009,ROUTES)
for start in [.10,.28,.55,.76]:
    i=int(start*179)
    line('Action / travelling pulse',beam[i:i+5],orange,.018,ROUTES)
for i in [29,82,138]:
    p=Vector(beam[i]);s=.045
    line('Action / square packet',[(p.x-s,p.y,p.z-s),(p.x+s,p.y,p.z-s),(p.x+s,p.y,p.z+s),(p.x-s,p.y,p.z+s)],white,.009,ROUTES,True)

# A second, quiet trajectory leaves the core into the distant field.
out=[]
for i in range(150):
    t=i/149
    p=C.lerp(Vector((4.6,2.6,1.35)),t)
    p.z+=1.05*math.sin(math.pi*t)
    p.y+=.30*math.sin(math.pi*t)
    out.append(tuple(p))
line('Route / outgoing arc',out,white,.006,ROUTES)
for i in range(8,147,13):sphere('Route / signal particle',out[i],.022,white,ROUTES,12)

# Sparse vector annotation occupies actual planes, rather than a wall of HUD cards.
for i,x in enumerate([-4.8,-3.6,-2.4,-1.2,0,1.2,2.4,3.6,4.8]):
    line('Front ruler / tick',[(x,-3.63,-.18),(x,-3.49,-.18)],muted,.006,NOTES)
    text('Front ruler / station %02d'%i,'%02d'%i,(x-.08,-3.88,-.17),.10,muted)
text('Instrument / etched descriptor','SIGNAL / OBSERVATORY',(-4.92,-3.1,-.12),.15,white)
text('Instrument / field code','FIELD 01', (3.60,-3.12,-.12),.15,muted)
text('Receiver / label','INPUT',(-3.7,-2.81,.08),.105,orange_dim)

# Two sectional readings rise from the right edge of the topography.
P=Vector((3.65,2.5,1.45))
frame=[tuple(P+Vector(v)) for v in [(-1.15,0,-.37),(1.15,0,-.37),(1.15,0,.67),(-1.15,0,.67)]]
line('Section / open signal window',frame,blue_dim,.007,NOTES,True)
for row in range(2):
    graph=[]
    for i in range(150):
        x=-1.05+2.1*i/149
        z=(.05+row*.4)+(.16 if row else .12)*math.sin(6*x+row)*math.exp(-x*x*1.4)
        graph.append(tuple(P+Vector((x,-.01,z))))
    line('Section / waveform %02d'%row,graph,white if row else green,.007,NOTES)
text('Section / label','RESONANCE',tuple(P+Vector((-1.15,0,.83))),.13,muted,rotation=(math.pi/2,0,0))
line('Section / probe lead',[(4.6,2.6,1.35),(4.6,2.6,.65),(4.6,2.3,height(4.6,2.3))],blue_dim,.006,NOTES)

# Distant stellar registration field: small open diamonds rather than lens flares.
cam_data=bpy.data.cameras.new('Camera / atlas overview')
cam=bpy.data.objects.new('Camera / atlas overview',cam_data)
RIG.objects.link(cam)
cam.location=(12.8,-18.5,14.5)
target=Vector((0,.1,1.1))
cam.rotation_euler=(target-Vector(cam.location)).to_track_quat('-Z','Y').to_euler()
cam_data.type='ORTHO'
cam_data.ortho_scale=17.9
scene.camera=cam
right=cam.rotation_euler.to_matrix()@Vector((1,0,0))
up=cam.rotation_euler.to_matrix()@Vector((0,1,0))
forward=cam.rotation_euler.to_matrix()@Vector((0,0,-1))
sky_center=target+forward*8
stars=[]
crosses=[]
for i in range(235):
    u=random.uniform(-9,9);v=random.uniform(-1,6.4)
    # Keep a quiet patch behind the listening core.
    if abs(u)<2.2 and v<3.7:continue
    p=sky_center+right*u+up*v
    r=random.uniform(.009,.022)*(1.8 if i%11==0 else 1)
    stars.append([tuple(p+up*r),tuple(p+right*r),tuple(p-up*r),tuple(p-right*r),tuple(p+up*r)])
    if i%13==0:
        crosses.extend([[tuple(p-up*r*2),tuple(p+up*r*2)],[tuple(p-right*r*2),tuple(p+right*r*2)]])
paths('Deep field / diamond stars',stars,blue_dim,.0035,SPACE)
paths('Deep field / registration stars',crosses,white,.003,SPACE)

# Lights reveal the physical black body; luminous vectors supply the image's rhythm.
def area(name,loc,energy,color,size,target=(0,0,0)):
    d=bpy.data.lights.new(name,'AREA');d.energy=energy;d.color=color;d.shape='DISK';d.size=size
    o=bpy.data.objects.new(name,d);RIG.objects.link(o);o.location=loc
    o.rotation_euler=(Vector(target)-Vector(loc)).to_track_quat('-Z','Y').to_euler()
    return o
area('Softbox / cool rim',(-4,4,9),850,(.30,.46,.70),7)
area('Softbox / pale overhead',(1,-2,10),650,(.65,.75,.84),8)
area('Softbox / warm side',(4,-3,4),220,(1,.25,.07),4)

# Tiny composition labels are physical text in the camera-facing plane.
def camera_text(name,body,u,v,size,mat=muted):
    ob=text(name,body,tuple(target+right*u+up*v-forward*3),size,mat)
    ob.rotation_euler=cam.rotation_euler
    return ob
camera_text('Study / title','THE LISTENING FIELD',-7.45,5.60,.26,white)
camera_text('Study / subtitle','SIGNAL OBSERVATORY / CONCEPT 01',-7.45,5.18,.105,muted)
camera_text('Study / lower left','VOICE / FIELD / ACTION',-7.45,-5.67,.12,muted)
camera_text('Study / lower right','LOCAL STUDY / 2026',4.65,-5.67,.10,muted)

# Gentle procedural movement remains editable; hero render is frame 1.
scene.frame_start=1;scene.frame_end=180
for f,a in [(1,0),(90,.18),(180,0)]:
    core_wire.rotation_euler.z=a
    core_wire.keyframe_insert(data_path='rotation_euler',frame=f)
# Geometry was generated in world coordinates: rotate around its own core, not origin.
from mathutils import Matrix as _Matrix
core_wire.data.transform(_Matrix.Translation(-C))
core_wire.location=C
scene.frame_set(1)

# Blender 5 compositor. The grain is packed, generated locally and deliberately faint.
tree=bpy.data.node_groups.new('FINISH / restrained phosphor', 'CompositorNodeTree')
scene.compositing_node_group=tree
tree.interface.new_socket(name='Image',in_out='OUTPUT',socket_type='NodeSocketColor')
nodes=tree.nodes;links=tree.links
rl=nodes.new('CompositorNodeRLayers');rl.location=(-500,160)
glow=nodes.new('CompositorNodeGlare');glow.name='PHOSPHOR / near glow';glow.label='Subtle light around a clear vector core';glow.location=(-260,160)
glow.inputs['Type'].default_value='Fog Glow'
glow.inputs['Quality'].default_value='High'
glow.inputs['Threshold'].default_value=.7
glow.inputs['Strength'].default_value=.55
glow.inputs['Size'].default_value=.5
links.new(rl.outputs['Image'],glow.inputs['Image'])
bloom=nodes.new('CompositorNodeGlare');bloom.name='PHOSPHOR / far afterglow';bloom.location=(-70,350)
bloom.inputs['Type'].default_value='Fog Glow';bloom.inputs['Quality'].default_value='High'
bloom.inputs['Threshold'].default_value=1.4;bloom.inputs['Strength'].default_value=.08;bloom.inputs['Size'].default_value=.72
links.new(glow.outputs['Image'],bloom.inputs['Image'])

w,h=scene.render.resolution_x,scene.render.resolution_y
grain=bpy.data.images.new('FINISH / packed phosphor grain',width=w,height=h)
try:
    import numpy as np
    rng=np.random.default_rng(1986)
    noise=rng.uniform(.84,1.0,(h,w)).astype(np.float32)
    noise[::3,:]*=.91
    pix=np.empty((h,w,4),dtype=np.float32)
    pix[:,:,:3]=noise[:,:,None];pix[:,:,3]=1
    grain.pixels.foreach_set(pix.ravel())
except ImportError:
    grain.generated_color=(.93,.93,.93,1)
grain.pack()
tex=nodes.new('CompositorNodeImage');tex.image=grain;tex.location=(-260,-100)
mix=nodes.new('ShaderNodeMix');mix.data_type='RGBA';mix.name='CRT / faint grain (mute for clean)';mix.blend_type='MULTIPLY';mix.inputs[0].default_value=.12;mix.location=(0,160)
links.new(bloom.outputs['Image'],mix.inputs[6]);links.new(tex.outputs['Image'],mix.inputs[7])
out_node=nodes.new('NodeGroupOutput');out_node.location=(230,160)
links.new(mix.outputs[2],out_node.inputs['Image'])

# A camera-ready workspace and an embedded explanation make the file useful in-app.
scene['concept']='The Listening Field / 黑暗中的私人信号观测站'
scene['palette']='graphite / faded cobalt / bone phosphor / ember orange for activity'
scene['reference_method']='Interpretation of user-supplied references; no reference image copied into geometry.'
scene['offline']='Built and rendered locally with Blender 5.2.3. No network calls or downloaded assets.'
scene['collections']='01 topology, 02 core, 03 trajectories, 04 body, 05 annotations, 06 distant signals, 07 rig'
readme=bpy.data.texts.new('START HERE / 场景说明')
readme.write('THE LISTENING FIELD / 信号观测站\n\n'
 'An editable concept study for iMic’s future identity.\n'
 '私人信号观测站：把不可见的声音显影为地形、轨道与可操作的结构。\n\n'
 'Numpad 0: overview camera. Z > Rendered: phosphor materials. F12: render.\n'
 'Frame 1 is the hero still; frames 1–180 contain a restrained core rotation.\n'
 'Collections separate topology, core, signal paths, chassis, annotations, stars and camera rig.\n'
 'FINISH compositor: PHOSPHOR controls glow; mute the CRT mix node for a clean finish.\n'
 'All geometry is procedural; materials, local font and finish texture are packed.\n'
 'This is a visual concept, not a selected product name or an interface implementation.\n')
for screen in bpy.data.screens:
    for a in screen.areas:
        if a.type=='VIEW_3D':
            a.spaces.active.region_3d.view_perspective='CAMERA'
            a.spaces.active.overlay.show_overlays=False
            a.spaces.active.shading.type='MATERIAL'
            a.spaces.active.shading.use_scene_world=True
            a.spaces.active.shading.use_scene_lights=True
            a.spaces.active.region_3d.view_camera_zoom=0
bpy.ops.object.select_all(action='DESELECT')
core_wire.select_set(True)
bpy.context.view_layer.objects.active=core_wire
scene.render.filepath=str(ROOT/('listening-field-draft.png' if DRAFT else 'listening-field.png'))
bpy.ops.wm.save_as_mainfile(filepath=str(ROOT/'listening-field.blend'))
bpy.ops.render.render(write_still=True)
print('ARTIFACT',scene.render.filepath,flush=True)

if not DRAFT:
    # Store an independently selectable close-up camera in the delivered project.
    detail_data=bpy.data.cameras.new('Camera / listening core close-up')
    detail=bpy.data.objects.new('Camera / listening core close-up',detail_data)
    RIG.objects.link(detail)
    detail.location=(6,-9,6.4)
    detail.rotation_euler=(C-Vector(detail.location)).to_track_quat('-Z','Y').to_euler()
    detail_data.type='ORTHO';detail_data.ortho_scale=7.1
    scene.camera=detail
    for ob in NOTES.objects:
        if ob.name.startswith('Study /'):ob.hide_render=True
    scene.render.resolution_x=1800;scene.render.resolution_y=1800
    scene.render.filepath=str(ROOT/'listening-core.png')
    bpy.ops.render.render(write_still=True)
    print('ARTIFACT',scene.render.filepath,flush=True)
    scene.camera=cam
    for ob in NOTES.objects:
        if ob.name.startswith('Study /'):ob.hide_render=False
    scene.render.resolution_x=2400;scene.render.resolution_y=1800
    scene.render.filepath=str(ROOT/'listening-field.png')
    bpy.ops.wm.save_as_mainfile(filepath=str(ROOT/'listening-field.blend'))
