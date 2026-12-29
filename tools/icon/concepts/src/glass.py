"""A small stand-in for the iOS 27 icon material: crisp filled layers, a little refraction at the rim,
a thin light line on the lit edge, a thin dark one opposite, soft contact shadow."""
from shapes import *
from scipy.ndimage import map_coordinates
def disc(x,y,cx,cy,r): return (np.hypot(x-cx,y-cy)-r).astype(np.float32)
def grads(d,px):
    gy,gx=np.gradient(d,px); l=np.maximum(np.hypot(gx,gy),1e-6); return gx/l,gy/l
def layer(B, d, fill, px, opacity=1., backblur=0., refr=0., rim=1., rimw=1.5, shadow=.45, sh_sig=20, sh_dy=12, light=(-.35,-.94), sheen=.10, dark=.35, bevel=26, blend='normal', shcol=(0.01,0.0,0.03)):
    s=1/px; cov=cover(d,px)
    if shadow:
        sh=blur(np.roll(cov,int(sh_dy*s),0),sh_sig*s)*shadow; B=B*(1-sh[...,None])+np.array(shcol,np.float32)*sh[...,None]
    nx,ny=grads(d,px)
    back=B if not backblur else blur(B,backblur*s)
    if refr:
        e=np.clip(1+d/bevel,0,1)**2; yy,xx=np.mgrid[0:B.shape[0],0:B.shape[1]].astype(np.float32)
        ox=xx-nx*e*refr*s; oy=yy-ny*e*refr*s
        back=np.stack([map_coordinates(back[...,k],[oy,ox],order=1,mode='nearest') for k in range(3)],-1)
    f=fill if isinstance(fill,np.ndarray) and fill.ndim==3 else np.broadcast_to(np.array(fill,np.float32),B.shape)
    op=opacity if isinstance(opacity,np.ndarray) else np.full(d.shape,opacity,np.float32)
    body=back*(1-op[...,None])+f*op[...,None]
    if blend=='lighter': body=1-(1-back)*(1-f*op[...,None])
    ln=nx*light[0]+ny*light[1]
    line=np.exp(-((d+rimw)/rimw)**2)
    hi=line*(np.clip(ln,0,1)**1.6+.45*np.clip(-ln,0,1)**3)*rim
    lo=line*np.clip(1-np.abs(ln),0,1)*dark
    body=body*(1-lo[...,None]*.6)+ (1-body)*np.clip(hi,0,1)[...,None]*.85
    if sheen: body=body+(1-body)*(np.clip(1+d/90,0,1)**2*np.clip(ln,0,1))[...,None]*sheen
    return B*(1-cov[...,None])+body*cov[...,None]
def lerp(a,b,t): return a+(b-a)*t
def moon_fill(x,y,cx,cy,r,c0,c1,ang=(-.4,-.9)):
    """soft directional shading in OKLab between two colours"""
    t=np.clip(.5+((x-cx)*ang[0]+(y-cy)*ang[1])/(2*r),0,1); return ramp(1-t,[(0,c0),(1,c1)])
