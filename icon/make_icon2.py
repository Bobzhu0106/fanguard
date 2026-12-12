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

def cbez(p0, c1, c2, p1, n=110):
    out = []
    for i in range(n + 1):
        t = i / n
        mt = 1 - t
        x = mt**3*p0[0] + 3*mt*mt*t*c1[0] + 3*mt*t*t*c2[0] + t**3*p1[0]
        y = mt**3*p0[1] + 3*mt*mt*t*c1[1] + 3*mt*t*t*c2[1] + t**3*p1[1]
        out.append((x, y))
    return out

# ---------- background: diagonal gradient + cyan glow ----------
small = 512
yy, xx = np.mgrid[0:small, 0:small]
t = (xx + yy) / (2 * (small - 1))
c1 = np.array([9, 14, 38], float)      # #090E26
c2 = np.array([76, 29, 149], float)    # #4C1D95
rgb = (c1[None, None, :] * (1 - t)[..., None] + c2[None, None, :] * t[..., None])

# radial cyan glow, upper-center
gx, gy = 0.5 * small, 0.32 * small
d = np.sqrt((xx - gx) ** 2 + (yy - gy) ** 2) / (0.55 * small)
glow = np.clip(1 - d, 0, 1) ** 2.2
cyan = np.array([34, 211, 238], float)
rgb = rgb + (cyan - rgb) * (glow[..., None] * 0.30)

grad = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8)).resize((S, S), Image.BICUBIC).convert("RGBA")

mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([M, M, S - M, S - M], radius=RAD, fill=255)
bg = Image.new("RGBA", (S, S), (0, 0, 0, 0))
bg = Image.composite(grad, bg, mask)

# inner bottom shade
shade = Image.new("RGBA", (S, S), (0, 0, 0, 0))
sd = ImageDraw.Draw(shade)
for i in range(120):
    y = S - M - i * 4
    sd.line([(M, y), (S - M, y)], fill=(0, 0, 0, int(30 * (1 - i / 120))))
shade = shade.filter(ImageFilter.GaussianBlur(S * 0.008))
shade.putalpha(Image.composite(shade.getchannel("A"), Image.new("L", (S, S), 0), mask))
bg = Image.alpha_composite(bg, shade)

# ---------- outer motion arc ----------
arc = Image.new("RGBA", (S, S), (0, 0, 0, 0))
R_ARC = SQ * 0.360
ImageDraw.Draw(arc).arc([CX - R_ARC, CY - R_ARC, CX + R_ARC, CY + R_ARC],
                        start=-70, end=55, fill=(34, 211, 238, 95),
                        width=int(SQ * 0.012))
arc = arc.filter(ImageFilter.GaussianBlur(S * 0.0015))
bg = Image.alpha_composite(bg, arc)

# ---------- 3 blades ----------
rh = SQ * 0.100
R = SQ * 0.320
blade_mask = Image.new("L", (S, S), 0)
bd = ImageDraw.Draw(blade_mask)
N = 3
for i in range(N):
    th = -math.pi / 2 + i * 2 * math.pi / N
    d = math.radians(27)
    phi = math.radians(36)
    p0 = polar(rh, th - d)
    p3 = polar(rh, th + d)
    tip = polar(R, th + phi)
    c1 = polar(R * 0.54, th - d * 0.25)
    c2 = polar(R * 0.90, th + phi * 0.50)
    c3 = polar(R * 0.50, th + phi + math.radians(40))
    c4 = polar(rh * 1.12, th + d * 1.02)
    pts = cbez(p0, c1, c2, tip)[:-1] + cbez(tip, c3, c4, p3)
    bd.polygon(pts, fill=255)
    tr = SQ * 0.026
    bd.ellipse([tip[0] - tr, tip[1] - tr, tip[0] + tr, tip[1] + tr], fill=255)

# blade gradient: white -> icy
bg2 = Image.new("RGBA", (S, S))
gd = ImageDraw.Draw(bg2)
for y in range(S):
    tt = y / (S - 1)
    r = int(255 * (1 - tt) + 196 * tt)
    g = int(255 * (1 - tt) + 232 * tt)
    b = int(255)
    gd.line([(0, y), (S, y)], fill=(r, g, b, 255))

# shadow
sh = blade_mask.filter(ImageFilter.GaussianBlur(S * 0.012)).point(lambda v: int(v * 0.35))
shimg = Image.new("RGBA", (S, S), (3, 8, 24, 0))
shimg.putalpha(sh)
bg = Image.alpha_composite(bg, shimg)

bg = Image.alpha_composite(bg, Image.composite(bg2, Image.new("RGBA", (S, S), (0, 0, 0, 0)), blade_mask))

# ---------- hub ----------
hub = Image.new("RGBA", (S, S), (0, 0, 0, 0))
hd = ImageDraw.Draw(hub)
R_HUB = SQ * 0.088
hd.ellipse([CX - R_HUB, CY - R_HUB, CX + R_HUB, CY + R_HUB], fill=(255, 255, 255, 255))
R_IN = SQ * 0.042
hd.ellipse([CX - R_IN, CY - R_IN, CX + R_IN, CY + R_IN], fill=(34, 211, 238, 255))
bg = Image.alpha_composite(bg, hub)

bg.save("/tmp/icon2_4096.png")
out = bg.resize((1024, 1024), Image.LANCZOS)
out.save("/tmp/icon2_1024.png")
print("done")
