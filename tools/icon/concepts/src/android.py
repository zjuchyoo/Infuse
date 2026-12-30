"""Android adaptive icon from the chosen icon (moon-ink): same scene on a canvas 1.5 times wider
(108dp canvas, launchers show the middle 72dp and cut it to a circle / squircle), plus a one-colour version for themed icons.
usage: android.py <android/app/src/main/res>"""
import os,sys; os.environ['NYX_CANVAS']='1536'
from moon3 import *
RES=sys.argv[1]
out,_=render3(N=3072,pal='ink',bg0=.54,phase=116,tex=.10,rimk=1.1)
for name,n in (('mdpi',108),('hdpi',162),('xhdpi',216),('xxhdpi',324),('xxxhdpi',432)):
    o=np.stack([np.asarray(Image.fromarray(out[...,c]).resize((n,n),Image.LANCZOS)) for c in range(3)],-1)      # shrink in linear light
    save(o,f'{RES}/mipmap-{name}/ic_launcher_foreground.png',dither=.6,seed=5)
# one-colour version: only opacity counts, the launcher picks the colour
import re; HERE=os.path.dirname(os.path.abspath(__file__)); SVG={'body':HERE+'/../../../../App/Resources/AppIconLayered.icon/Assets/body.svg','crescent':HERE+'/crescent.svg'}      # both written by layers.py
path=lambda f: re.search(r'<path d="([^"]+)"',open(SVG[f]).read()).group(1)
os.makedirs(RES+'/drawable',exist_ok=True)
open(RES+'/drawable/ic_launcher_monochrome.xml','w',encoding='utf8').write(f'''<?xml version="1.0" encoding="utf-8"?>
<!-- 安卓 13 起「主题图标」用的单色版，由 tools/icon/concepts/src/android.py 生成 -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="1536"
    android:viewportHeight="1536">
    <group android:translateX="256" android:translateY="256">
        <path android:fillColor="#FFFFFFFF" android:fillAlpha="0.42" android:pathData="{path('body')}" />
        <path android:fillColor="#FFFFFFFF" android:pathData="{path('crescent')}" />
    </group>
</vector>
''')
