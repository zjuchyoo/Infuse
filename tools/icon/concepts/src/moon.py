"""Outline of the moon whose dark side is a play button: full left limb, soft apex on the right."""
import sys,json; from shapes import *
PALS={}
def body_outline(scale=1.06, dx=-6, dy=0, r=64, bul=(150,10,10), sm=28, V=((410,276),(410,748),(796,512))):
    V=np.array(V,float); c=np.array([512.,512.]); V=(V-c)*scale+c+[dx,dy]+(SIZE-1024)/2; return soften(arc_tri(V,r*scale,[b*scale for b in bul]),sm)
