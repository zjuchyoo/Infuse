import sys; from nyxart import *
def grade(a, expo=1.0, bloom=.10):
    s=a.shape[0]/1024; hot=np.clip(a-1.0,0,8); g=sum(blur(hot,sg*s)*w for sg,w in ((6,.4),(24,.3),(80,.2),(200,.1)))
    x=(a+g*bloom*6)*expo; return 1-np.exp(-x*1.05)
if __name__=='__main__':
    a=np.load(sys.argv[1]+'.npy'); o=grade(a); Image.fromarray((lin2srgb(o)*255).clip(0,255).astype('uint8')).save(sys.argv[1]+'.png')
