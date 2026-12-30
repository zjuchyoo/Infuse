"""Turn a flat outline into a smooth pebble: solve lap(h) = -1 inside, h = 0 on the edge, height = k*sqrt(h).
For a circle this is exactly a sphere; for any other outline it is the natural 'inflated' shape, no creases."""
import numpy as np, scipy.sparse as sp, scipy.sparse.linalg as sla
from scipy.ndimage import zoom, map_coordinates
from nyxart import grid, poly_sdf, SIZE
def solve(P, n=384):
    x,y=grid(n); d=poly_sdf(x,y,P); m=d<0; idx=-np.ones(m.shape,int); idx[m]=np.arange(m.sum()); H=SIZE/n
    I,J=np.where(m); k=idx[I,J]; rows=[];cols=[];vals=[]; diag=np.zeros(len(k))
    for di,dj in ((0,1),(0,-1),(1,0),(-1,0)):
        a,b=I+di,J+dj; inn=m[a,b]; th=np.where(inn,1.0,np.clip(-d[I,J]/np.maximum(d[a,b]-d[I,J],1e-6),.08,1.))   # sub-pixel edge
        diag+=1/th; q=idx[a,b][inn]; rows.append(k[inn]);cols.append(q);vals.append(-np.ones(inn.sum()))
    A=sp.csr_matrix((np.concatenate([diag]+vals),(np.concatenate([k]+rows),np.concatenate([k]+cols))),shape=(len(k),)*2)
    A=(A+A.T)/2; h=np.zeros(m.shape); h[m]=sla.spsolve(A.tocsc(),np.full(len(k),H*H)); return h.astype(np.float32)
def normals(P, N, k=2.0, n=int(384*SIZE/1024)):
    """unit normals (nx,ny,nz) on an N grid + height"""
    h=solve(P,n); H=SIZE/n; hs=np.where(h>0,h,0); gy,gx=np.gradient(hs,H)
    f=N/n; c=(np.arange(N)+.5)/f-.5; Y,X=np.meshgrid(c,c,indexing='ij')
    up=lambda a: map_coordinates(a,[Y,X],order=1,mode='nearest').astype(np.float32)
    from scipy.ndimage import gaussian_filter
    hh,gx,gy=up(hs),up(gx),up(gy); hh,gx,gy=[gaussian_filter(v,f*.9) for v in (hh,gx,gy)]
    z=k*np.sqrt(np.maximum(hh,0)); a=-k*gx; b=-k*gy; c_=2*np.sqrt(np.maximum(hh,1e-4)); l=np.sqrt(a*a+b*b+c_*c_); return a/l,b/l,c_/l,z
