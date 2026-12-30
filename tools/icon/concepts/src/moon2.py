import sys,json; from moon import *; from inflate import normals
PALS.update({
 # orbital sunrise: a thin burn, then straight into blue hour
 'orbit':[(0,'#FFFBF2'),(.07,'#FFEBC6'),(.145,'#FFC97A'),(.22,'#FF9A3E'),(.30,'#F0713A'),(.385,'#C05A52'),(.47,'#87546F'),(.57,'#54507F'),(.70,'#2D3B74'),(.85,'#142456'),(1,'#08112E')],
 'orbit2':[(0,'#FFFBF2'),(.07,'#FFEBC6'),(.145,'#FFC97A'),(.22,'#FF9A3E'),(.30,'#EE6E36'),(.385,'#B65648'),(.47,'#79505F'),(.57,'#464D6B'),(.70,'#214063'),(.85,'#0E294A'),(1,'#071529')],
 'orbit3':[(0,'#FFFBF2'),(.07,'#FFEBC6'),(.145,'#FFC97A'),(.22,'#FF9A3E'),(.30,'#EC6A34'),(.385,'#AE4B3F'),(.47,'#6E3F4B'),(.57,'#3D3048'),(.70,'#221F3A'),(.85,'#131228'),(1,'#0A0916')],
})
def render(N=1024, phase=104, pal='orbit', dec=3.0, gain=1.0, bg0=.56, bg1=1., bgr=1000, glow=1., soft=.06, wrapw=.36, thick=1.7,
           lit=((0,'#FFFFFF'),(.28,'#FFF7E4'),(.70,'#FFD694'),(1,'#FFA24A')), weights=(.6,.40,.22,.12,.075,.05,.035),
           base='#05060D', skyc='#3B56A8', skyk=.30, rimc='#A9BEFF', rimk=.95, rimdir=(.62,-.78), rimp=3.2, stars=(), shape=None, warm=.10):
    x,y=grid(N); px=SIZE/N; s=N/SIZE
    P=body_outline(**(shape or {})); d=poly_sdf(x,y,P); body=cover(d,px)
    it,ib=np.argmin(P[:,1]),np.argmax(P[:,1]); T,Bm=P[it],P[ib]; left=P[:,0].min(); right=P[:,0].max(); M=np.array([left+phase,(T[1]+Bm[1])/2])
    h=(T[0]+Bm[0])/2-M[0]; L=np.hypot(*(Bm-T)); Rt=(L*L/4+h*h)/(2*h); o=np.array([M[0]+Rt,M[1]])
    dt=(np.hypot(x-o[0],y-o[1])-Rt).astype(np.float32); litc=np.clip(.5+dt/max(px,1.3),0,1)*body
    I=np.zeros_like(litc)
    for sig,ww in zip((3,8,20,48,105,220,400),weights): I+=blur(litc,sig*s)*ww
    ld=np.log10(np.maximum(I*glow,1e-7)); tg=np.clip((np.log10(gain)-ld)/dec,0,1.2)
    rr=np.hypot(x-left,(y-M[1])*.92)/bgr; tb=bg0+(bg1-bg0)*np.clip(rr,0,1.3)**.85
    tt=-soft*np.log(np.exp(-tg/soft)+np.exp(-tb/soft)); sky=ramp(np.clip(tt,0,1),PALS[pal])
    for (sx,sy,sr,sa) in stars:
        q=np.hypot(x-sx,y-sy); sky=sky+(sa*(cover(q-sr,px)+.10*np.exp(-(q/(sr*3))**2)))[...,None]*hexlin('#FFF4E2').astype(np.float32)
    nx,ny,nz,z=normals(P,N,thick); C=lambda c: hexlin(c).astype(np.float32)
    fres=np.clip(1-nz,0,1)**rimp; a=np.clip(nx*rimdir[0]+ny*rimdir[1],0,1)
    up=np.clip(.5-.5*ny+.28*nx,0,1)**2
    b=C(base)+ (up*(1-nz)**.8*skyk*.35)[...,None]*C(skyc) + (fres*a**1.5*rimk)[...,None]*C(rimc)
    b=b+(np.clip(1-nz,0,1)**2.2*np.clip(-nx*.4+ny,0,1)*warm)[...,None]*C('#FF8A3C')
    near=np.clip(blur(litc,11*s)*2.0,0,1); wrap=np.exp(-np.clip(-dt,0,None)/6.0)*wrapw*near; b=b+wrap[...,None]*C('#FF7A12')
    w=np.maximum(-d,0)+np.maximum(dt,0); q=np.clip(-d/np.maximum(w,1),0,1); day=ramp(q,list(lit))
    ins=day*litc[...,None]+b*(1-litc[...,None]); return sky*(1-body[...,None])+ins*body[...,None],dict(P=P,d=d,dt=dt,nz=nz,z=z,sky=sky,dark=b,day=day,lit=litc,body=body)
def finish(out, path, seed=5):
    """box down to one pixel per unit, then a grain of noise so dark gradients do not band"""
    f=int(out.shape[0]//SIZE); o=down(out,f) if f>1 else out; save(o,path,dither=.8,seed=seed)
if __name__=='__main__':
    kw=json.loads(sys.argv[2]) if len(sys.argv)>2 else {}; finish(render(**kw)[0],sys.argv[1])
