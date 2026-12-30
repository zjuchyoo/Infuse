import sys,json; from moon2 import *; from lunar import seas,craters,scatter
PALS.update({
 'ink':  [(0,'#FFFBF2'),(.07,'#FFECC8'),(.145,'#FFCB7E'),(.225,'#FF9C40'),(.315,'#F07435'),(.41,'#B8533F'),(.50,'#77404A'),(.60,'#432E48'),(.72,'#262140'),(.86,'#15142C'),(1,'#0B0A19')],
 'blue': [(0,'#FFFBF2'),(.07,'#FFECC8'),(.145,'#FFCB7E'),(.225,'#FF9C40'),(.315,'#F07435'),(.41,'#BE5C4C'),(.50,'#82536A'),(.60,'#4B4A74'),(.72,'#27356A'),(.86,'#14224F'),(1,'#080F2A')],
 'teal': [(0,'#FFFBF2'),(.07,'#FFECC8'),(.145,'#FFCB7E'),(.225,'#FF9C40'),(.315,'#EE7033'),(.41,'#B25743'),(.50,'#745058'),(.60,'#3F4A63'),(.72,'#1D3C5A'),(.86,'#0D2641'),(1,'#061323')],
})
GL=(.6,.40,.23,.135,.088,.06,.043)
def render3(N=1024, pal='ink', tex=.20, phase=108, bg0=.60, cr=.0, crn=70, crseed=4, **k):
    k=dict(dict(weights=GL,gain=1.0,dec=3.0,thick=1.7,wrapw=.34,warm=.08),**k)
    out,g=render(N=N,pal=pal,phase=phase,bg0=bg0,**k)
    if tex:
        x,y=grid(N); P=g['P']; left=P[:,0].min(); cy=(P[:,1].min()+P[:,1].max())/2; R=(P[:,1].max()-P[:,1].min())/2
        m=seas(x,y,left+R*1.0,cy,R,strength=tex,seed=11); lit=np.clip(.5+g['dt'],0,1)*cover(g['d'],SIZE/N); edge=np.clip(-g['d']/26,0,1)     # keep the burning limb clean
        a=(lit*edge)[...,None]; out=out*(1-a)+out*np.stack([m**.55,m**1.0,m**1.6],-1)*a
    if cr:
        x,y=grid(N); P=g['P']; left=P[:,0].min(); it,ib=np.argmin(P[:,1]),np.argmax(P[:,1]); T,B=P[it],P[ib]; M=np.array([left+phase,(T[1]+B[1])/2]); h=(T[0]+B[0])/2-M[0]; L=np.hypot(*(B-T)); Rt=(L*L/4+h*h)/(2*h); o=np.array([M[0]+Rt,M[1]])
        s=craters(x,y,scatter(P,left,T,B,o,Rt,n=crn,seed=crseed)); lit=np.clip(.5+g['dt'],0,1)*cover(g['d'],SIZE/N); far=np.clip(1-g['dt']/phase,0,1)      # 1 at the terminator, 0 at the limb
        a=(lit*(.25+.75*far))[...,None]*cr; sh=np.clip(-s,0,1.4)[...,None]*a; hi=np.clip(s,0,1.4)[...,None]*a
        out=out*(1-sh*np.array([.55,.85,1.0],np.float32)); out=out+(1-out)*hi*np.array([.7,.8,.8],np.float32)
    return out,g
if __name__=='__main__':
    kw=json.loads(sys.argv[2]) if len(sys.argv)>2 else {}; finish(render3(**kw)[0],sys.argv[1])
