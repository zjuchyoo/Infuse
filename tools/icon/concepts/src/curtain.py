"""Night curtain pulled aside; the gap it leaves is a play button. Blender / Cycles."""
import bpy, sys, json, math, numpy as np
kw=json.loads(sys.argv[2]) if len(sys.argv)>2 else {}
RES=kw.get('res',384); SPP=kw.get('spp',48); FOLDS=kw.get('folds',7.5); AMP=kw.get('amp',.085); WARM=kw.get('warm',5.0); COOL=kw.get('cool',26.); COL=kw.get('col',(.030,.022,.115)); TRANS=kw.get('trans',.28); SHEEN=kw.get('sheen',.6); ROUGH=kw.get('rough',.42)
bpy.ops.wm.read_factory_settings(use_empty=True); sc=bpy.context.scene
def mesh(name,X,Y,Z,mat):
    n,m=X.shape; v=np.stack([X,Y,Z],-1).reshape(-1,3); i=np.arange(n*m).reshape(n,m); f=np.stack([i[:-1,:-1],i[1:,:-1],i[1:,1:],i[:-1,1:]],-1).reshape(-1,4)
    me=bpy.data.meshes.new(name); me.from_pydata(v.tolist(),[],f.tolist()); me.polygons.foreach_set('use_smooth',[True]*len(me.polygons)); me.update(); o=bpy.data.objects.new(name,me); sc.collection.objects.link(o); me.materials.append(mat); return o
def cloth():
    m=bpy.data.materials.new('silk'); m.use_nodes=True; nt=m.node_tree; nt.nodes.clear(); N=nt.nodes.new; out=N('ShaderNodeOutputMaterial'); p=N('ShaderNodeBsdfPrincipled'); t=N('ShaderNodeBsdfTranslucent'); mx=N('ShaderNodeMixShader')
    p.inputs['Base Color'].default_value=(*COL,1); p.inputs['Roughness'].default_value=ROUGH; p.inputs['Sheen Weight'].default_value=SHEEN; p.inputs['Sheen Roughness'].default_value=.35; p.inputs['Sheen Tint'].default_value=(*kw.get('stint',(.42,.50,1)),1); p.inputs['Specular IOR Level'].default_value=.55
    t.inputs['Color'].default_value=(*kw.get('tcol',(.80,.30,.10)),1); mx.inputs[0].default_value=TRANS; nt.links.new(p.outputs[0],mx.inputs[1]); nt.links.new(t.outputs[0],mx.inputs[2]); nt.links.new(mx.outputs[0],out.inputs[0]); return m
silk=cloth()
def folds(u,phase=0.):
    # broad soft pleats of uneven width, a couple of finer ones riding on top
    w=u+.045*np.sin(2*np.pi*1.3*u+.7+phase)+.02*np.sin(2*np.pi*3.1*u+2.0)
    a=2*np.pi*FOLDS*w+phase; return .72*np.cos(a)+.20*np.cos(.52*a+1.3)+.13*np.cos(1.93*a+.4)
# --- the big drape: gathered at the right, sweeping back up and down
nu,nv=900,700; u=np.linspace(0,1,nu)[:,None]; v=np.linspace(-1,1,nv)[None,:]
tx,ty=kw.get('tie',(.60,.0)); av=np.abs(v)
yy=np.sign(v)*(av**1.0)*1.35                                     # straight down the frame
ex=tx-(tx+kw.get('reach',1.28))*np.clip((np.sqrt(yy**2+kw.get('soft',.10)**2)-kw.get('soft',.10))/1.35,0,1)**kw.get('curve',.80)*1.18     # free edge
rs=np.sqrt(yy**2+.12**2)-.12; rx=kw.get('far',1.22)+.55*np.clip(rs/1.35*1.25,0,1)**1.05                                       # far side
X=ex+(rx-ex)*u**.92; Y=np.broadcast_to(yy,X.shape); wid=(rx-ex); Z=folds(u)*AMP*np.clip(wid/1.1,.42,1.3)*(1-.30*np.exp(-(yy/.16)**2))*(1-.30*np.clip(av-.35,0,1))+.02*np.sin(3.1*yy+5*u)*np.clip(av*1.5,0,1)
Z=Z+.10*np.exp(-(yy/.22)**2)*(u*(1-u)*4)                                    # pinched bundle at the tie
Z=Z+.16*(1-np.exp(-u/.03))*0
drape=mesh('drape',X,Y,Z,silk)
# --- plain panel on the left
lx=kw.get('left',-.46); u2=np.linspace(0,1,420)[:,None]; v2=np.linspace(-1.3,1.3,60)[None,:]; X2=np.broadcast_to(-1.35+(lx+1.35)*u2,(420,60)); Y2=np.broadcast_to(v2,X2.shape); Z2=np.broadcast_to(.26+np.sin(2*np.pi*kw.get('pf',2.6)*u2+kw.get('pp',2.2))*AMP*1.05,X2.shape).copy(); Z2=Z2+.014*np.sin(2.2*v2+6*u2); X2=X2+.010*np.sin(2.6*v2+.6)*u2
panel=mesh('panel',X2,Y2,Z2,silk)
# --- glow behind
def emit(name,strength,stops,center,scale):
    m=bpy.data.materials.new(name); m.use_nodes=True; nt=m.node_tree; nt.nodes.clear(); N=nt.nodes.new; o=N('ShaderNodeOutputMaterial'); e=N('ShaderNodeEmission'); g=N('ShaderNodeTexGradient'); g.gradient_type='SPHERICAL'; mp=N('ShaderNodeMapping'); tc=N('ShaderNodeTexCoord'); r=N('ShaderNodeValToRGB')
    mp.inputs['Location'].default_value=(-center[0]/scale,-center[1]/scale,0); mp.inputs['Scale'].default_value=(1/scale,1/scale,0)
    while len(r.color_ramp.elements)<len(stops): r.color_ramp.elements.new(.5)
    for el,(pos,c) in zip(r.color_ramp.elements,stops): el.position=pos; el.color=(*c,1)
    nt.links.new(tc.outputs['Object'],mp.inputs[0]); nt.links.new(mp.outputs[0],g.inputs[0]); nt.links.new(g.outputs['Color'],r.inputs[0]); nt.links.new(r.outputs[0],e.inputs[0]); e.inputs[1].default_value=strength; nt.links.new(e.outputs[0],o.inputs[0]); return m
bg=emit('sky',WARM,[tuple([q[0],tuple(q[1])]) for q in kw.get('sky',[(0,(.42,.07,.05)),(.35,(.95,.20,.05)),(.70,(1,.46,.12)),(1,(1,.86,.55))])],kw.get('sun',(-.18,-.02)),kw.get('sunr',1.05))
g=np.linspace(-1.6,1.6,2); GX,GY=np.meshgrid(g,g,indexing='ij'); back=mesh('back',GX,GY,np.full(GX.shape,-.55),bg)
if kw.get('moon'):
    mx,my,mr=kw['moon']; a=np.linspace(0,2*np.pi,241)[:,None]; rr=np.linspace(0,1,40)[None,:]
    dm=emit('moon',kw.get('moonk',3.2),[(0,tuple(kw.get('moonc1',(1,.62,.26)))),(.45,(1,.82,.50)),(1,(1,.95,.80))],(-.10,.12),mr*1.35); disc=mesh('disc',mr*rr*np.cos(a),mr*rr*np.sin(a),np.zeros((241,40)),dm); disc.location=(mx,my,-.50); disc.visible_diffuse=True
# --- cool key from the upper left front, faint violet fill
def area(loc,rot,size,power,col):
    l=bpy.data.lights.new('a','AREA'); l.energy=power; l.size=size; l.color=col; o=bpy.data.objects.new('a',l); o.location=loc; o.rotation_euler=rot; sc.collection.objects.link(o); return o
from mathutils import Vector
def aim(o,t=(0,0,0)): o.rotation_euler=(Vector(t)-o.location).to_track_quat('-Z','Y').to_euler()
k=area((-1.7,2.3,1.6),(0,0,0),.9,COOL,tuple(kw.get('keycol',(.42,.52,1.0)))); aim(k,(.1,.1,0)); k2=area((2.2,-1.6,2.0),(0,0,0),1.4,COOL*.22,(.62,.35,1.0)); aim(k2)
cam=bpy.data.cameras.new('c'); cam.type='ORTHO'; cam.ortho_scale=2.0; co=bpy.data.objects.new('c',cam); co.location=(0,0,5); sc.collection.objects.link(co); sc.camera=co
w=bpy.data.worlds.new('w'); w.use_nodes=True; w.node_tree.nodes['Background'].inputs[0].default_value=(.02,.02,.06,1); w.node_tree.nodes['Background'].inputs[1].default_value=.25; sc.world=w
sc.render.engine='CYCLES'; sc.cycles.device='CPU'; sc.cycles.samples=SPP; sc.cycles.use_denoising=True; sc.cycles.max_bounces=kw.get('bounces',2); sc.render.resolution_x=sc.render.resolution_y=RES; sc.render.threads_mode='FIXED'; sc.render.threads=kw.get('threads',4)
sc.view_settings.view_transform='Raw'; sc.render.image_settings.file_format='OPEN_EXR'; sc.render.image_settings.color_depth='32'; sc.render.filepath=sys.argv[1]+'.exr'; bpy.ops.render.render(write_still=True)
im=bpy.data.images.load(sys.argv[1]+'.exr'); im.colorspace_settings.name='Non-Color'; a=np.array(im.pixels[:],np.float32).reshape(RES,RES,4)[::-1,:,:3]; np.save(sys.argv[1]+'.npy',a)
