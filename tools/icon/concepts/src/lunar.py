"""Faint lunar markings: a few overlapping seas with soft shores plus a little fine mottling. Values around 1.0 multiply the surface."""
import numpy as np
from scipy.ndimage import gaussian_filter, zoom
def noise(n, cells, seed):
    r=np.random.default_rng(seed).standard_normal((cells+3,cells+3)); z=zoom(r,(n/cells),order=3)[:n+8,:n+8]; return z[:n,:n]
def smoothstep(t):
    t=np.clip(t,0,1); return t*t*(3-2*t)
def seas(x,y,cx,cy,R,strength=.16,seed=11,rot=0.):
    """positions loosely follow the real near side: Procellarum/Imbrium left, Serenitatis/Tranquillitatis right"""
    n=x.shape[0]; u=(x-cx)/R; v=(y-cy)/R; c,s=np.cos(rot),np.sin(rot); u,v=u*c-v*s,u*s+v*c
    w1=noise(n,7,seed)*.075+noise(n,17,seed+1)*.040+noise(n,40,seed+7)*.012; w2=noise(n,7,seed+2)*.075+noise(n,17,seed+3)*.040+noise(n,40,seed+8)*.012; uu,vv=u+w1,v+w2; m=np.zeros_like(u)
    for a,b,r,k in ((-.30,-.42,.31,1.),(-.62,-.08,.30,.9),(-.52,.24,.22,.75),(-.20,.34,.17,.7),(.20,-.36,.19,.95),(.38,-.10,.23,1.),(.62,-.24,.12,.8),(.62,.10,.15,.75),(.42,.22,.12,.65),(.04,-.10,.13,.35)):
        q=np.hypot(uu-a,vv-b)/r; m=1-(1-m)*(1-k*smoothstep((1.30-q)/.75))
    fine=noise(n,60,seed+5)*.10+noise(n,130,seed+6)*.05
    return (1-strength*np.clip(m*(1+fine),0,1.2)+fine*strength*.10).astype(np.float32)
def craters(x,y,items,light=(-1.,0.)):
    """sum of small bowls with raised rims; returns slope towards the light (+ = catches light, - = shade)"""
    g=np.zeros_like(x)
    for cx,cy,r,k in items:
        dx,dy=(x-cx)/r,(y-cy)/r; q=np.hypot(dx,dy); near=q<2.2
        if not near.any(): continue
        # height: bowl inside, rim at q=1, gone by q=2 ; derivative dh/dq
        dh=np.where(q<1, 1.9*q*np.exp(-((q-.75)/.42)**2), -1.25*np.exp(-((q-1.12)/.24)**2))
        sl=dh*(dx*light[0]+dy*light[1])/np.maximum(q,1e-3); g+=np.where(near,-sl*k,0)
    return g.astype(np.float32)
def scatter(P,left,T,B,o,Rt,n=70,seed=4,rmin=3.2,rmax=21.):
    """crater positions inside the lit crescent, denser near the day/night line"""
    rng=np.random.default_rng(seed); out=[]; top,bot=T[1],B[1]; tries=0
    while len(out)<n and tries<20000:
        tries+=1; yy=rng.uniform(top+40,bot-40); xt=o[0]-np.sqrt(max(Rt**2-(yy-o[1])**2,0)); row=P[np.abs(P[:,1]-yy)<1.5]; xl=row[:,0].min() if len(row) else left
        w=xt-xl; 
        if w<22: continue
        f=1-rng.beta(1.0,2.0); r=rmin+(rmax-rmin)*rng.random()**4.2; xx=xl+w*f
        if xx-r<xl+10: continue
        if any(np.hypot(xx-a,yy-b)<(r+c)*1.05 for a,b,c,_ in out): continue
        out.append((xx,yy,r,float(np.clip(.35+.75*f,0,1))))
    return out
