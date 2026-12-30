from nyxart import *
def arc_tri(V, r, bul, n=9000):
    """Triangle from corner points V (3x2, clockwise on screen), corner radius r, per side bulge (sagitta, px).
    Built as big arcs tangent to small corner arcs, then the curvature jump is smoothed away."""
    V=np.array(V,float); pts=[]
    K=3; seg=[]
    for k in range(K):
        a,b=V[k],V[(k+1)%K]; m=(a+b)/2; L=np.hypot(*(b-a)); t=(b-a)/L; nrm=np.array([t[1],-t[0]])
        if (m-V.mean(0))@nrm<0: nrm=-nrm
        h=max(bul[k],1e-3); Rb=(L*L/4+h*h)/(2*h)          # arc through both corner centres
        seg.append((m-nrm*(Rb-h),Rb+r,a,b))
    for k in range(K):
        o,Rb,a,b=seg[k]; a0=np.arctan2(*(a-o)[::-1]); a1=np.arctan2(*(b-o)[::-1]); d=(a1-a0+np.pi)%(2*np.pi)-np.pi
        th=a0+d*np.linspace(0,1,2400,endpoint=False); pts.append(np.stack([o[0]+Rb*np.cos(th),o[1]+Rb*np.sin(th)],1))
        o2=seg[(k+1)%K][0]; c=b; b0=np.arctan2(*(c-o)[::-1]); b1=np.arctan2(*(c-o2)[::-1]); d=(b1-b0+np.pi)%(2*np.pi)-np.pi
        th=b0+d*np.linspace(0,1,1200,endpoint=False); pts.append(np.stack([c[0]+r*np.cos(th),c[1]+r*np.sin(th)],1))
    P=np.concatenate(pts); ds=np.hypot(*(np.roll(P,-1,0)-P).T); s=np.concatenate([[0],np.cumsum(ds)]); u=np.linspace(0,s[-1],n,endpoint=False)
    Q=np.concatenate([P,P[:1]]); P=np.stack([np.interp(u,s,Q[:,0]),np.interp(u,s,Q[:,1])],1)
    return P
def soften(P, sig):
    """gaussian smoothing along the outline: turns 'arc meets arc' into continuous curvature (like Apple's corners)"""
    from scipy.ndimage import gaussian_filter1d
    ds=np.hypot(*(np.roll(P,-1,0)-P).T).mean(); return gaussian_filter1d(P,sig/ds,axis=0,mode='wrap')
