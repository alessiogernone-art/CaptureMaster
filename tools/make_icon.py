import sys, numpy as np
from PIL import Image, ImageDraw, ImageFilter
# variante: lista di (posizione, colore) lungo la diagonale in alto a sinistra -> in basso a destra
VARIANTS = {
 "sunset": [(0,"#FFB340"),(0.45,"#FF4F6D"),(1,"#7A3CF0")],
 "ocean":  [(0,"#5AC8FA"),(0.5,"#2F6BFF"),(1,"#3A1FA8")],
 "graphite":[(0,"#5A5A62"),(1,"#121214")],
}
def hexrgb(h): h=h.lstrip("#"); return np.array([int(h[i:i+2],16) for i in (0,2,4)],float)
def gradient(n, stops):
    y,x=np.mgrid[0:n,0:n]/(n-1)
    t=np.clip((x*0.45+y*0.85)/1.3,0,1)      # diagonale morbida, più verticale (come le icone iOS)
    out=np.zeros((n,n,3))
    for (p0,c0),(p1,c1) in zip(stops,stops[1:]):
        m=(t>=p0)&(t<=p1); k=((t-p0)/(p1-p0))[m][:,None]
        out[m]=hexrgb(c0)*(1-k)+hexrgb(c1)*k
    # luce in alto, come il vetro delle icone Apple
    hl=np.clip(1-y*1.6,0,1)[...,None]*0.10
    out=out*(1-hl)+255*hl
    return Image.fromarray(out.clip(0,255).astype("uint8"),"RGB")
def glyph(n):
    S=4; N=n*S; c=N/2; m=Image.new("L",(N,N),0); d=ImageDraw.Draw(m)
    def ring(r,w):
        d.ellipse([c-r-w/2,c-r-w/2,c+r+w/2,c+r+w/2],fill=255); d.ellipse([c-r+w/2,c-r+w/2,c+r-w/2,c+r-w/2],fill=0)
    k=N/1024
    ring(302*k,56*k)
    d.rectangle([c+120*k, c-112*k, N, c+112*k], fill=0)     # apertura del C, taglio orizzontale
    ring(186*k,54*k)
    return m.resize((n,n),Image.LANCZOS)
def icon(n, stops):
    bg=gradient(n,stops).convert("RGBA")
    g=glyph(n)
    sh=Image.new("RGBA",(n,n),(0,0,0,0)); sh.putalpha(g.point(lambda v:int(v*0.28)))
    sh=sh.filter(ImageFilter.GaussianBlur(n/90)); bg.alpha_composite(sh,(0,int(n/120)))
    white=Image.new("RGBA",(n,n),(255,255,255,0)); white.putalpha(g); bg.alpha_composite(white)
    return bg.convert("RGB")
if __name__=="__main__":
    out=sys.argv[1]; v=sys.argv[2] if len(sys.argv)>2 else None
    if v is None:   # anteprima delle varianti con angoli arrotondati come su iPad
        sheet=Image.new("RGB",(3*300+40,340),(24,24,26))
        for i,(name,st) in enumerate(VARIANTS.items()):
            im=icon(512,st).resize((260,260),Image.LANCZOS); mk=Image.new("L",(260,260),0)
            ImageDraw.Draw(mk).rounded_rectangle([0,0,259,259],radius=58,fill=255)
            sheet.paste(im,(30+i*300,30),mk)
        sheet.save(out)
    else:
        for n in (1024,512,192,180,167,152,32): icon(n,VARIANTS[v]).save(f"{out}/icon-{n}.png")
