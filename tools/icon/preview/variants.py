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
sky=lambda:group("Sky",[layer("sky","sky.png",False)],specular=False,shadow=("none",0))
cres=lambda glass=False:group("Crescent",[layer("crescent","crescent.png",glass)],specular=glass,shadow=("none",0))
dark=lambda tint=.30,**k:group("Dark side",[layer("shade","shade.png",False),layer("body","body.svg",True,tint)],**k)
# JSON 里写在前面的一组在上层（2026-12-29 用 ictool 试出来的）
V={
 # 立体的明暗是画好的，边缘那道会动的高光、投影交给系统
 "Mix":icon([cres(),dark(shadow=("neutral",.35)),sky()]),
 # 同上，暗面半透，后面的橙光渗进来
 "MixClear":icon([cres(),dark(.42,shadow=("neutral",.35),glassy=.35,blur=.5),sky()]),
 # 同上，月牙也当玻璃
 "MixLens":icon([cres(True),dark(None,shadow=("neutral",.35)),sky()]),
 # 不要投影
 "MixBare":icon([cres(),dark(.20,shadow=("none",0)),sky()]),
 # 现在这张平图，放进同一个格式里对照
 "FlatIcon":icon([group("Flat",[layer("flat","flat.png",False)],specular=False,shadow=("none",0))]),
}
shutil.rmtree(OUT,ignore_errors=True)
for n,j in V.items():
    d=os.path.join(OUT,n+'.icon'); os.makedirs(d+'/Assets'); used={l["image-name"] for g in j["groups"] for l in g["layers"]}
    for f in used: shutil.copy(os.path.join(HERE,'..','concepts','moon-ink.png') if f=='flat.png' else os.path.join(SRC,f),os.path.join(d,'Assets',f))
    json.dump(j,open(d+'/icon.json','w',encoding='utf8'),ensure_ascii=False,indent=2)
print(sorted(V))
