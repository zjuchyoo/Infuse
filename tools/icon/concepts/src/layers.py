"""Splits the chosen icon (moon-ink) into the layers Apple's .icon format wants:
sky.png (night + glow, full bleed), body.svg (dark side, the play button), crescent.svg (daylight).
The system adds its own rim light, shadow and glass, so none of that is baked in here.
usage: layers.py <Nyx.icon folder>"""
import os
from moon3 import *
OUT=sys.argv[1]; os.makedirs(OUT+'/Assets',exist_ok=True)
PHASE,BG0=116,.54
P=body_outline(); it,ib=np.argmin(P[:,1]),np.argmax(P[:,1]); T,B=P[it],P[ib]; left=P[:,0].min(); M=np.array([left+PHASE,(T[1]+B[1])/2])
h=(T[0]+B[0])/2-M[0]; L=np.hypot(*(B-T)); Rt=(L*L/4+h*h)/(2*h); o=np.array([M[0]+Rt,M[1]])
# ---- sky: same light as moon2.render, without the body in front
N=2048; x,y=grid(N); px=1024/N; s=N/1024; d=poly_sdf(x,y,P)
dt=(np.hypot(x-o[0],y-o[1])-Rt).astype(np.float32); lit=np.clip(.5+dt/max(px,1.3),0,1)*cover(d,px)
I=sum(blur(lit,sig*s)*w for sig,w in zip((3,8,20,48,105,220,400),GL))
tg=np.clip(-np.log10(np.maximum(I,1e-7))/3.0,0,1.2); tb=BG0+(1-BG0)*np.clip(np.hypot(x-left,(y-M[1])*.92)/1000,0,1.3)**.85
sky=ramp(np.clip(-.06*np.log(np.exp(-tg/.06)+np.exp(-tb/.06)),0,1),PALS['ink']); finish(sky,OUT+'/Assets/sky.png')
# ---- shapes as smooth curves
def resample(Q,n,closed):
    R=np.vstack([Q,Q[:1]]) if closed else Q; a=np.r_[0,np.cumsum(np.hypot(*np.diff(R,axis=0).T))]; t=np.linspace(0,a[-1],n+1)[:-1] if closed else np.linspace(0,a[-1],n)
    return np.stack([np.interp(t,a,R[:,0]),np.interp(t,a,R[:,1])],1)
def spline(Q,closed):
    n=len(Q); s=f'M{Q[0,0]:.2f} {Q[0,1]:.2f}'
    for i in range(n if closed else n-1):
        p0=Q[(i-1)%n] if closed or i else Q[i]; p1=Q[i]; p2=Q[(i+1)%n]; p3=Q[(i+2)%n] if closed or i+2<n else p2
        a,b=p1+(p2-p0)/6,p2-(p3-p1)/6; s+=f'C{a[0]:.2f} {a[1]:.2f} {b[0]:.2f} {b[1]:.2f} {p2[0]:.2f} {p2[1]:.2f}'
    return s+('Z' if closed else '')
n=len(P); a=P[np.arange(it,it+n)%n]; k=np.argmin(np.hypot(*(a-B).T)); w1=a[:k+1]; w2=np.vstack([a[k:],a[:1]])[::-1]; limb=w1 if w1[:,0].min()<w2[:,0].min() else w2
# the dark side stops half way under the crescent, so no dark hairline shows along the bright limb
r2=w2[::-1] if limb is w1 else w1; mid=PHASE*.5; q=(T[0]+B[0])/2-(left+PHASE-mid); r1=(L*L/4+q*q)/(2*q)
body=spline(resample(r2 if np.hypot(*(r2[0]-T))<5 else r2[::-1],64,False),False)+f'A{r1:.2f} {r1:.2f} 0 0 1 {T[0]:.2f} {T[1]:.2f}Z'; cres=spline(resample(limb,44,False),False)+f'A{Rt:.2f} {Rt:.2f} 0 0 1 {T[0]:.2f} {T[1]:.2f}Z'
svg=lambda defs,path:f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><defs>{defs}</defs><path d="{path}" fill="url(#g)"/></svg>\n'
open(OUT+'/Assets/body.svg','w').write(svg('<linearGradient id="g" gradientUnits="userSpaceOnUse" x1="300" y1="560" x2="840" y2="380"><stop offset="0" stop-color="#05060D"/><stop offset="1" stop-color="#171A33"/></linearGradient>',body))
R=Rt+PHASE; f=lambda q:1-q*PHASE/R
open(OUT+'/Assets/crescent.svg','w').write(svg(f'<radialGradient id="g" gradientUnits="userSpaceOnUse" cx="{o[0]:.2f}" cy="{o[1]:.2f}" r="{R:.2f}"><stop offset="{f(1):.4f}" stop-color="#FFA24A"/><stop offset="{f(.70):.4f}" stop-color="#FFD694"/><stop offset="{f(.28):.4f}" stop-color="#FFF7E4"/><stop offset="1" stop-color="#FFFFFF"/></radialGradient>',cres))
