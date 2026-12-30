"""Shared helpers: grid, shapes as signed distance fields, glare, tone mapping, colour."""
import os, numpy as np
from scipy.ndimage import gaussian_filter, zoom
from scipy.spatial import cKDTree
from PIL import Image

SIZE=float(os.environ.get('NYX_CANVAS',1024))   # width of the canvas in icon units; 1536 for Android (the outer third is only seen when the launcher moves it)
def grid(n, size=None):
    size=size or SIZE; a=(np.arange(n)+.5)*size/n
    x,y=np.meshgrid(a,a); return x.astype(np.float32),y.astype(np.float32)

def srgb2lin(c):
    c=np.asarray(c,dtype=np.float64); return np.where(c<=.04045,c/12.92,((c+.055)/1.055)**2.4)
def lin2srgb(c):
    c=np.clip(c,0,None); return np.where(c<=.0031308,c*12.92,1.055*np.power(c,1/2.4)-.055)
def hexlin(h):
    h=h.lstrip('#'); return srgb2lin(np.array([int(h[i:i+2],16)/255 for i in (0,2,4)]))

M1=np.array([[0.4122214708,0.5363325363,0.0514459929],[0.2119034982,0.6806995451,0.1073969566],[0.0883024619,0.2817188376,0.6299787005]])
M2=np.array([[0.2104542553,0.7936177850,-0.0040720468],[1.9779984951,-2.4285922050,0.4505937099],[0.0259040371,0.7827717662,-0.8086757660]])
def lin2oklab(c): return np.cbrt(np.clip(c@M1.T,0,None))@M2.T
def oklab2lin(l): return ((l@np.linalg.inv(M2).T)**3)@np.linalg.inv(M1).T

def ramp(t, stops):
    """smooth OKLab ramp. stops=[(pos,'#hex'),...]; returns linear rgb"""
    from scipy.interpolate import PchipInterpolator
    p=np.array([s[0] for s in stops],float); c=np.array([lin2oklab(hexlin(s[1])) for s in stops])
    f=PchipInterpolator(p,c,axis=0); sh=t.shape
    return np.clip(oklab2lin(f(np.clip(t,p[0],p[-1]).ravel())),0,None).reshape(sh+(3,)).astype(np.float32)

def smooth(e0,e1,x):
    t=np.clip((x-e0)/(e1-e0),0,1); return t*t*(3-2*t)

# ---- shapes -------------------------------------------------------------
def supertri_contour(R, p=5.0, n=6000, cx=512., cy=512., rot=0.0, stretch=1.0):
    """'Super-triangle': p-norm of three half planes. Smooth everywhere, slightly inflated sides."""
    th=np.linspace(0,2*np.pi,n,endpoint=False)
    nrm=np.array([np.pi, np.pi/3, -np.pi/3])+rot
    s=np.zeros_like(th)
    for a in nrm: s+=np.maximum(np.cos(th-a),0)**p
    r=R*0.5/ (s**(1/p))          # inradius R/2 for a triangle of circumradius R
    x=cx+r*np.cos(th)*stretch; y=cy+r*np.sin(th)
    return np.stack([x,y],1)

def poly_sdf(x,y,pts):
    """exact signed distance to a dense closed contour (negative inside)"""
    tree=cKDTree(pts); P=np.stack([x.ravel(),y.ravel()],1)
    d,i=tree.query(P,k=1,workers=-1)
    n=len(pts); a=pts[i]; out=None
    for j in (1,-1):
        b=pts[(i+j)%n]; ab=b-a; t=np.clip(((P-a)*ab).sum(1)/np.maximum((ab**2).sum(1),1e-12),0,1)
        q=np.hypot(*(P-(a+ab*t[:,None])).T); out=q if out is None else np.minimum(out,q)
    # inside test via angle table (star-shaped contour round its centroid)
    c=pts.mean(0); ang=np.arctan2(pts[:,1]-c[1],pts[:,0]-c[0]); rad=np.hypot(pts[:,0]-c[0],pts[:,1]-c[1]); o=np.argsort(ang)
    pa=np.arctan2(P[:,1]-c[1],P[:,0]-c[0]); pr=np.hypot(P[:,0]-c[0],P[:,1]-c[1])
    lim=np.interp(pa,ang[o],rad[o],period=2*np.pi)
    out=np.where(pr<lim,-out,out)
    return out.reshape(x.shape).astype(np.float32)

def cover(d, px):  # antialiased coverage from sdf, px = size of a pixel in units
    return np.clip(.5-d/px,0,1).astype(np.float32)

# ---- light --------------------------------------------------------------
def blur(a, s):
    """big gaussian blurs through a downsampled copy"""
    if s<=0: return a
    f=max(1,int(s//6)); 
    if f==1: return gaussian_filter(a,(s,s)+(0,)*(a.ndim-2),mode='constant')
    n=a.shape[0]; m=n//f*f
    if m!=n:
        f=max(k for k in range(1,f+1) if n%k==0)
        if f==1: return gaussian_filter(a,(s,s)+(0,)*(a.ndim-2),mode='constant')
    sh=(n//f,f,n//f,f)+a.shape[2:]
    lo=a.reshape(sh).mean((1,3)); lo=gaussian_filter(lo,(s/f,s/f)+(0,)*(a.ndim-2),mode='constant')
    return zoom(lo,(f,f)+(1,)*(a.ndim-2),order=1,grid_mode=True,mode='nearest').astype(np.float32)

def filmic(x):
    """soft shoulder, keeps blacks; per channel so hot orange burns to yellow then white"""
    a,b,c,d,e=2.51,.03,2.43,.59,.14
    return np.clip((x*(a*x+b))/(x*(c*x+d)+e),0,1)
def shoulder(x, k=1.0): return 1-np.exp(-x*k)

def down(a, f):
    n=a.shape[0]//f; return a.reshape((n,f,n,f)+a.shape[2:]).mean((1,3))

def save(lin, path, dither=1.0, seed=7):
    s=lin2srgb(np.clip(lin,0,1))*255; rng=np.random.default_rng(seed)
    s=s+(rng.random(s.shape[:2])[...,None]-rng.random(s.shape[:2])[...,None])*dither
    Image.fromarray(np.clip(np.round(s),0,255).astype(np.uint8)).save(path)
