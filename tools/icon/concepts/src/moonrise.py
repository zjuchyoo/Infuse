import sys,json; from glass import *; from lunar import seas; from moon2 import finish
def render(N=1024, r=246, path=((398,622),(460,558),(530,494),(612,430)), cols=None, ops=(1,1,1,1), bg=None, glow=.55, rim=.75, shadow=.55, tex=.13, glowc='#FF7A2A', refr=0, sheen=.12):
    x,y=grid(N); px=1024/N
    cols=cols or [('#4B2C86','#2A1758'),('#A33A72','#6A2466'),('#FF8636','#E6462B'),('#FFFDF6','#FFE2AC')]
    bg=bg or [(0,'#241E4A'),(.45,'#15132F'),(1,'#090816')]
    B=ramp(np.clip((y*.86+(x)*-.22+225)/1024,0,1),bg); fx,fy=path[-1]
    d=np.hypot(x-fx,y-fy); B=B+(np.exp(-np.maximum(d-r,0)/120)*glow*.16)[...,None]*hexlin(glowc).astype(np.float32)
    for i,((cx,cy),(a,b),o) in enumerate(zip(path,cols,ops)):
        f=moon_fill(x,y,cx,cy,r,a,b,ang=(-.45,-.9)); 
        if tex: m=seas(x,y,cx,cy,r,strength=tex*(1.0 if i==len(path)-1 else .9),seed=11); f=f*np.stack([m**.6,m,m**1.5],-1)
        B=layer(B,disc(x,y,cx,cy,r),f,px,opacity=o,refr=refr,rim=rim,shadow=shadow,sh_sig=22,sh_dy=8,sheen=sheen,rimw=1.6)
    return np.clip(B,0,1)
if __name__=='__main__': finish(render(**(json.loads(sys.argv[2]) if len(sys.argv)>2 else {})),sys.argv[1])
