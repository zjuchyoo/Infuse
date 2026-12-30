"""把 App/Resources/AppIconLayered.icon 的三层拼成几种不同的玻璃效果，写到 icons/<名字>.icon，给模拟器和 ictool 比着看。
用法：python3 variants.py（在哪跑都行，只用自带的库）"""
import json,os,shutil
HERE=os.path.dirname(os.path.abspath(__file__)); SRC=os.path.join(HERE,*['..']*3,'App','Resources','AppIconLayered.icon','Assets'); OUT=os.path.join(HERE,'icons')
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
 # 选中的做法：立体的明暗是画好的，暗面边缘的高光交给系统
 "Nyx":icon([cres(),dark(shadow=("none",0)),sky()]),
 # 月牙也当玻璃
 "NyxLens":icon([cres(True),dark(shadow=("none",0)),sky()]),
 # 透明、色调样式里暗面亮一点
 "NyxLight":icon([cres(),dark(.42,shadow=("none",0)),sky()]),
 # 现在这张平图，放进同一个格式里对照
 "FlatIcon":icon([group("Flat",[layer("flat","flat.png",False)],specular=False,shadow=("none",0))]),
}
shutil.rmtree(OUT,ignore_errors=True)
for n,j in V.items():
    d=os.path.join(OUT,n+'.icon'); os.makedirs(d+'/Assets'); used={l["image-name"] for g in j["groups"] for l in g["layers"]}
    for f in used: shutil.copy(os.path.join(HERE,'..','concepts','moon-ink.png') if f=='flat.png' else os.path.join(SRC,f),os.path.join(d,'Assets',f))
    json.dump(j,open(d+'/icon.json','w',encoding='utf8'),ensure_ascii=False,indent=2)
print(sorted(V))
