"""把 Nyx.icon 的三层拼成几种不同的玻璃效果，写到 icons/<名字>.icon，给模拟器和 ictool 比着看。
用法：python3 variants.py（在哪跑都行，只用自带的库）"""
import json,os,shutil
HERE=os.path.dirname(os.path.abspath(__file__)); SRC=os.path.join(HERE,'..','Nyx.icon','Assets'); OUT=os.path.join(HERE,'icons')
gray=lambda v:{"solid":f"extended-gray:{v:.5f},1.00000"}
def layer(name,img,glass,tint=None,**k):
    l={"name":name,"image-name":img,"glass":glass,**k}
    if tint is not None: l["fill-specializations"]=[{"appearance":"tinted","value":gray(tint)}]
    return l
def group(name,layers,specular=True,shadow=("neutral",.5),glassy=0,blur=None,lighting="individual",**k):
    g={"name":name,"layers":layers,"lighting":lighting,"specular":specular,"shadow":{"kind":shadow[0],"opacity":shadow[1]},"translucency":{"enabled":glassy>0,"value":glassy or .5},**k}
    if blur is not None: g["blur-material"]=blur
    return g
def icon(groups,fill="srgb:0.08235,0.07843,0.17255,1.00000"): return {"fill":{"solid":fill},"groups":groups,"supported-platforms":{"squares":"shared"}}
sky=lambda:group("Sky",[layer("sky","sky.png",False)],specular=False,shadow=("none",0),**{"hidden-specializations":[{"appearance":"tinted","value":True}]})
cres=lambda glass,**k:group("Crescent",[layer("crescent","crescent.svg",glass,1.0)],specular=glass,shadow=("none",0),**k)
V={
 # 不透明的石头：暗面和月牙各自一圈高光
 "GlassA":icon([cres(True),group("Dark side",[layer("body","body.svg",True,.42)]),sky()]),
 # 深色玻璃：暗面透一点后面的橙光，月牙当成光，不当玻璃
 "GlassB":icon([cres(False),group("Dark side",[layer("body","body.svg",True,.42)],glassy=.45,blur=.5),sky()]),
 # 整颗月亮算一块玻璃：只有外轮廓一圈高光，明暗交界线上没有
 "GlassC":icon([group("Moon",[layer("crescent","crescent.svg",True,1.0),layer("body","body.svg",True,.42)],lighting="combined"),sky()]),
 # 试层的先后顺序（A 倒过来）：哪个图看得到月亮，哪个顺序就是对的
 "OrderTest":icon([sky(),group("Dark side",[layer("body","body.svg",True,.42)]),cres(True)]),
 # 现在这张平图，放进同一个格式里对照
 "FlatIcon":icon([group("Flat",[layer("flat","flat.png",False)],specular=False,shadow=("none",0))]),
}
shutil.rmtree(OUT,ignore_errors=True)
for n,j in V.items():
    d=os.path.join(OUT,n+'.icon'); os.makedirs(d+'/Assets'); used={l["image-name"] for g in j["groups"] for l in g["layers"]}
    for f in used: shutil.copy(os.path.join(HERE,'..','concepts','moon-ink.png') if f=='flat.png' else os.path.join(SRC,f),os.path.join(d,'Assets',f))
    json.dump(j,open(d+'/icon.json','w',encoding='utf8'),ensure_ascii=False,indent=2)
print(sorted(V))
