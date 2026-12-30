"""Final grade of the curtain render: repaints the light in the gap with a smooth ramp, cools the silk."""
from grade import *
from scipy.ndimage import label, distance_transform_edt
def post(name='F2', stops=None, c=(388,500), rx=470, ry=400, edge=.22, ew=90, cool=.0, dark=1.0):
    a=np.load(name+'.npy').astype(np.float32); o=grade(a).astype(np.float32); n=o.shape[0]; s=n/1024
    L=a@np.array([.2126,.7152,.0722],np.float32); m=L>.80*min(np.median(L[int(505*s):int(519*s),int(770*s):int(790*s)]),np.median(L[int(212*s):int(222*s),int(284*s):int(294*s)]))
    lb,_=label(m); m=lb==lb[int(512*s),int(400*s)]
    # soft edge: the render's own antialiasing, limited to a thin band round the opening
    ref=blur(np.where(m,L,0),3*s)/np.maximum(blur(m.astype(np.float32),3*s),1e-3)
    band=blur(m.astype(np.float32),1.1*s)>.02
    al=np.where(m,1,np.where(band,np.clip((L/np.maximum(ref,1e-3)-.30)/.6,0,1),0)).astype(np.float32)
    x,y=grid(n); r=np.hypot((x-c[0])/rx,(y-c[1])/ry)
    d=distance_transform_edt(m)/s; t=r+edge*np.exp(-d/ew)
    sky=ramp(t,stops or [(0,'#FFFBEC'),(.30,'#FFEDBE'),(.62,'#FFC565'),(.95,'#FF8E33'),(1.35,'#F0531C')])
    if cool:
        lab=lin2oklab(o); C=np.hypot(lab[...,1],lab[...,2]); h=np.degrees(np.arctan2(lab[...,2],lab[...,1]))%360
        w=smooth(268,292,h)*(1-smooth(325,350,h)); h2=h-w*cool; h2=np.radians(h2)
        o=np.clip(oklab2lin(np.stack([lab[...,0]*dark,C*np.cos(h2),C*np.sin(h2)],-1)),0,None).astype(np.float32)
    return o*(1-al[...,None])+sky*al[...,None], al
if __name__=='__main__':      # curtain_post.py <name without extension> <out.png>
    o,_=post(sys.argv[1],edge=.17,ew=75,cool=20,c=(362,512),rx=520,ry=430,stops=[(0,'#FFFCF0'),(.32,'#FFEBB8'),(.66,'#FFBE5C'),(1.0,'#FF8230'),(1.4,'#E0451C')])
    save(o,sys.argv[2],dither=.8)
