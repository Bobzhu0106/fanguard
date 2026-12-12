import math
from PIL import Image, ImageDraw, ImageFilter

S = 4096            # supersampled canvas
M = 208             # margin (4x)
SQ = S - 2 * M      # rounded square size
RAD = int(SQ * 0.224)

CX = CY = S / 2
R_TIP = SQ * 0.300
R_HUB = SQ * 0.098
R_RING = SQ * 0.348
RING_W = SQ * 0.013

def polar(r, a):
    return (CX + r * math.cos(a), CY + r * math.sin(a))

def qbez(p0, p1, p2, n=90):
    out = []
    for i in range(n + 1):
        t = i / n
        x = (1 - t) ** 2 * p0[0] + 2 * (1 - t) * t * p1[0] + t * t * p2[0]
        y = (1 - t) ** 2 * p0[1] + 2 * (1 - t) * t * p1[1] + t * t * p2[1]
        out.append((x, y))
    return out

# ---------- background ----------
bg = Image.new("RGBA", (S, S), (0, 0, 0, 0))
grad = Image.new("RGBA", (S, S))
gd = ImageDraw.Draw(grad)
top = (10, 26, 47)
bot = (18, 84, 105)
for y in range(S):
    t = y / (S - 1)
    r = int(top[0] + (bot[0] - top[0]) * t)
    g = int(top[1] + (bot[1] - top[1]) * t)
    b = int(top[2] + (bot[2] - top[2]) * t)
    gd.line([(0, y), (S, y)], fill=(r, g, b, 255))

# radial glow top-left
glow = Image.new("L", (S, S), 0)
gld = ImageDraw.Draw(glow)
gx, gy = S * 0.32, S * 0.24
for i in range(60, 0, -1):
    rr = S * 0.62 * i / 60
    a = int(46 * (1 - i / 60) ** 1.5)
    gld.ellipse([gx - rr, gy - rr, gx + rr, gy + rr], fill=a)
glow = glow.filter(ImageFilter.GaussianBlur(S * 0.02))
white = Image.new("RGBA", (S, S), (255, 255, 255, 255))
grad = Image.composite(white, grad, glow)

# mask rounded square
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([M, M, S - M, S - M], radius=RAD, fill=255)
bg = Image.composite(grad, bg, mask)

# subtle inner shadow at bottom
shade = Image.new("RGBA", (S, S), (0, 0, 0, 0))
shd = ImageDraw.Draw(shade)
shd.rounded_rectangle([M, M, S - M, S - M], radius=RAD, fill=(0, 0, 0, 0))
for i in range(120):
    y = S - M - i * 4
    a = int(26 * (1 - i / 120))
    shd.line([(M, y), (S - M, y)], fill=(0, 0, 0, a))
shade = shade.filter(ImageFilter.GaussianBlur(S * 0.008))
shade.putalpha(Image.composite(shade.getchannel("A"), Image.new("L", (S, S), 0), mask))
bg = Image.alpha_composite(bg, shade)

# ---------- ring ----------
ring = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(ring).ellipse(
    [CX - R_RING, CY - R_RING, CX + R_RING, CY + R_RING],
    outline=(120, 232, 216, 105), width=int(RING_W))
bg = Image.alpha_composite(bg, ring)

# ---------- blades ----------
blades = Image.new("L", (S, S), 0)
bd = ImageDraw.Draw(blades)
N = 5
for i in range(N):
    th = -math.pi / 2 + i * 2 * math.pi / N
    d = math.radians(25)     # half base width
    phi = math.radians(30)   # sweep forward
    p0 = polar(R_HUB * 1.02, th - d)
    p3 = polar(R_HUB * 1.02, th + d)
    tip = polar(R_TIP, th + phi)
    cA = polar(R_TIP * 0.55, th - d * 0.15)
    cB = polar(R_TIP * 0.60, th + phi + math.radians(34))
    pts = qbez(p0, cA, tip) + qbez(tip, cB, p3)[1:]
    bd.polygon(pts, fill=255)

# blade gradient: white -> icy blue
blade_grad = Image.new("RGBA", (S, S))
bgd = ImageDraw.Draw(blade_grad)
ctop = (255, 255, 255)
cbot = (176, 226, 255)
for y in range(S):
    t = y / (S - 1)
    r = int(ctop[0] + (cbot[0] - ctop[0]) * t)
    g = int(ctop[1] + (cbot[1] - ctop[1]) * t)
    b = int(ctop[2] + (cbot[2] - ctop[2]) * t)
    bgd.line([(0, y), (S, y)], fill=(r, g, b, 255))
bg = Image.alpha_composite(bg, Image.composite(blade_grad, Image.new("RGBA", (S, S), (0, 0, 0, 0)), blades))

# soft shadow under blades
shadow = blades.filter(ImageFilter.GaussianBlur(S * 0.012))
shadow = shadow.point(lambda v: int(v * 0.30))
sh = Image.new("RGBA", (S, S), (4, 20, 34, 0))
sh.putalpha(shadow)
bg = Image.alpha_composite(bg, sh)

# blades again on top for crispness
bg = Image.alpha_composite(bg, Image.composite(blade_grad, Image.new("RGBA", (S, S), (0, 0, 0, 0)), blades))

# ---------- hub ----------
hub = Image.new("RGBA", (S, S), (0, 0, 0, 0))
hd = ImageDraw.Draw(hub)
hd.ellipse([CX - R_HUB, CY - R_HUB, CX + R_HUB, CY + R_HUB], fill=(255, 255, 255, 255))
inner = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(inner).ellipse(
    [CX - R_HUB * 0.46, CY - R_HUB * 0.46, CX + R_HUB * 0.46, CY + R_HUB * 0.46],
    fill=(94, 234, 212, 255))
hub = Image.alpha_composite(hub, inner)
bg = Image.alpha_composite(bg, hub)

# ---------- output ----------
bg.save("/tmp/icon4096.png")
out = bg.resize((1024, 1024), Image.LANCZOS)
out.save("/tmp/icon1024.png")
print("saved /tmp/icon1024.png")
