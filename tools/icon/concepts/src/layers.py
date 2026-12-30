"""Splits the chosen icon (moon-ink) into the layers Apple's .icon format wants. Stacked, they give back the flat picture:
sky.png (night + glow, full bleed), body.svg (the dark side, one plain colour: the system turns it into glass),
shade.png (the soft light on the dark side, painted by us), crescent.png (daylight).
The thin highlight along the edge and the glass are the system's job, so they are not baked in.
usage: layers.py <App/Resources/AppIconLayered.icon>"""
import os
from moon3 import *
OUT=sys.argv[1]; os.makedirs(OUT+'/Assets',exist_ok=True)
PHASE,BASE=116,'#05060D'; N=2048
out,g=render3(N=N,pal='ink',bg0=.54,phase=PHASE,tex=.10,rimk=1.1)
finish(g['sky'],OUT+'/Assets/sky.png')
def rgba(c,a,path):
    """c: colour as stored (0..1), a: opacity, both on the big grid -> 1024 PNG, shrunk without dark fringes"""
    a=a[...,None].astype(np.float32); p=down(c*a,2); a=down(a,2); c=np.where(a>1e-4,p/np.maximum(a,1e-4),0); rng=np.random.default_rng(5); c=c*255+(rng.random(a.shape)-rng.random(a.shape))*.8
    Image.fromarray(np.clip(np.round(np.concatenate([c,a*255],-1)),0,255).astype(np.uint8),'RGBA').save(path)
enc=lambda c:lin2srgb(np.clip(c,0,1)).astype(np.float32)
lit=g['lit']; body=g['body']; want=enc(g['dark']); base=enc(hexlin(BASE))
a=np.clip(((want-base)/(1-base)).max(-1),0,1)                      # least opacity that turns the plain base into the painted one
c=np.where(a[...,None]>1e-4,(want-base*(1-a[...,None]))/np.maximum(a[...,None],1e-4),0); rgba(np.clip(c,0,1),a*body*np.clip(3-g['dt'],0,1),OUT+'/Assets/shade.png')   # ends just under the crescent
from scipy.ndimage import distance_transform_edt
ix=distance_transform_edt(lit<=.98,return_distances=False,return_indices=True); rgba(enc(out)[ix[0],ix[1]],lit,OUT+'/Assets/crescent.png')   # edge pixels borrow the colour from just inside
P=g['P']; it,ib=np.argmin(P[:,1]),np.argmax(P[:,1]); T,B=P[it],P[ib]; left=P[:,0].min(); L=np.hypot(*(B-T))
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
# under the crescent the dark side follows the bright limb, a little inside it: no corner at the tips for the system's highlight to turn into, and no dark hairline along the limb
r2=w2[::-1] if limb is w1 else w1; r2=resample(r2 if np.hypot(*(r2[0]-T))<5 else r2[::-1],64,False)            # visible edge, top -> bottom
l2=resample(limb if np.hypot(*(limb[0]-B))<5 else limb[::-1],64,False); t=np.gradient(l2,axis=0); t/=np.hypot(*t.T)[:,None]; q=np.stack([-t[:,1],t[:,0]],1)
if (q[32]*(np.array([600,512])-l2[32])).sum()<0: q=-q                                                          # inwards
e=np.hypot(*np.diff(l2,axis=0).T); e=np.r_[0,np.cumsum(e)]; l2=l2+q*(9*np.clip(np.minimum(e,e[-1]-e)/90,0,1)**.8)[:,None]
body=spline(np.vstack([r2,l2[1:-1]]),True)
open(OUT+'/Assets/body.svg','w').write(f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><path d="{body}" fill="{BASE}"/></svg>\n')
# the crescent as a plain shape: only used for Android's one-colour icon
M=np.array([left+PHASE,(T[1]+B[1])/2]); h=(T[0]+B[0])/2-M[0]; Rt=(L*L/4+h*h)/(2*h); cres=spline(resample(limb,44,False),False)+f'A{Rt:.2f} {Rt:.2f} 0 0 1 {T[0]:.2f} {T[1]:.2f}Z'
open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'crescent.svg'),'w').write(f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><path d="{cres}" fill="#FFF7E4"/></svg>\n')
