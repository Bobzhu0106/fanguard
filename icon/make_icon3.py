import math
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

S = 4096
M = 208
SQ = S - 2 * M
RAD = int(SQ * 0.224)
CX = CY = S / 2

def polar(r, a):
    return (CX + r * math.cos(a), CY + r * math.sin(a))

def cbez(p0, c1, c2, p1, n):
    out = []
    for i in range(n + 1):
        t = i / n
        mt = 1 - t
        x = mt**3*p0[0] + 3*mt*mt*t*c1[0] + 3*mt*t*t*c2[0] + t**3*p1[0]
        y = mt**3*p0[1] + 3*mt*mt*t*c1[1] + 3*mt*t*t*c2[1] + t**3*p1[1]
        out.append((x, y))
    return out

# ---------- background ----------
small = 512
yy, xx = np.mgrid[0:small, 0:small]
t = (xx + 0.65 * yy) / (small * 1.65)
c1 = np.array([10, 15, 40], float)     # deep navy
c2 = np.array([91, 33, 182], float)    # violet
rgb = c1[None, None, :] * (1 - t)[..., None] + c2[None, None, :] * t[..., None]
gx, gy = 0.5 * small, 0.30 * small
d = np.sqrt((xx - gx) ** 2 + (yy - gy) ** 2) / (0.52 * small)
glow = np.clip(1 - d, 0, 1) ** 2.0
rgb = rgb + (np.array([56, 189, 248], float) - rgb) * (glow[..., None] * 0.26)
grad = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8)).resize((S, S), Image.BICUBIC).convert("RGBA")

mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([M, M, S - M, S - M], radius=RAD, fill=255)
bg = Image.new("RGBA", (S, S), (0, 0, 0, 0))
bg = Image.composite(grad, bg, mask)

# bottom shade
shade = Image.new("RGBA", (S, S), (0, 0, 0, 0))
sd = ImageDraw.Draw(shade)
for i in range(120):
    y = S - M - i * 4
    sd.line([(M, y), (S - M, y)], fill=(0, 0, 0, int(28 * (1 - i / 120))))
shade = shade.filter(ImageFilter.GaussianBlur(S * 0.008))
shade.putalpha(Image.composite(shade.getchannel("A"), Image.new("L", (S, S), 0), mask))
bg = Image.alpha_composite(bg, shade)

# ---------- blades: tapered curved strokes ----------
blade = Image.new("L", (S, S), 0)
bd = ImageDraw.Draw(blade)
N = 3
for i in range(N):
    th = -math.pi / 2 + i * 2 * math.pi / N
    p0 = polar(SQ * 0.055, th)
    p3 = polar(SQ * 0.315, th + math.radians(44))
    c1 = polar(SQ * 0.150, th + math.radians(2))
    c2 = polar(SQ * 0.290, th + math.radians(32))
    steps = 160
    for k in range(steps + 1):
        tt = k / steps
        x = (1-tt)**3*p0[0] + 3*(1-tt)**2*tt*c1[0] + 3*(1-tt)*tt*tt*c2[0] + tt**3*p3[0]
        y = (1-tt)**3*p0[1] + 3*(1-tt)**2*tt*c1[1] + 3*(1-tt)*tt*tt*c2[1] + tt**3*p3[1]
        r = SQ * (0.080 * (1 - tt) ** 1.3 + 0.024 * tt)   # taper
        bd.ellipse([x - r, y - r, x + r, y + r], fill=255)

# shadow
sh = blade.filter(ImageFilter.GaussianBlur(S * 0.014)).point(lambda v: int(v * 0.40))
shimg = Image.new("RGBA", (S, S), (3, 8, 24, 0))
shimg.putalpha(sh)
bg = Image.alpha_composite(bg, shimg)

# blade gradient
grad2 = Image.new("RGBA", (S, S))
gd = ImageDraw.Draw(grad2)
for y in range(S):
    tt = y / (S - 1)
    r = int(255 * (1 - tt) + 205 * tt)
    g = int(255 * (1 - tt) + 236 * tt)
    b = 255
    gd.line([(0, y), (S, y)], fill=(r, g, b, 255))
bg = Image.alpha_composite(bg, Image.composite(grad2, Image.new("RGBA", (S, S), (0, 0, 0, 0)), blade))

# ---------- hub ----------
hub = Image.new("RGBA", (S, S), (0, 0, 0, 0))
hd = ImageDraw.Draw(hub)
R_HUB = SQ * 0.092
hd.ellipse([CX - R_HUB, CY - R_HUB, CX + R_HUB, CY + R_HUB], fill=(255, 255, 255, 255))
R_IN = SQ * 0.045
hd.ellipse([CX - R_IN, CY - R_IN, CX + R_IN, CY + R_IN], fill=(34, 211, 238, 255))
bg = Image.alpha_composite(bg, hub)

bg.save("/tmp/icon3_4096.png")
bg.resize((1024, 1024), Image.LANCZOS).save("/tmp/icon3_1024.png")
print("done")
