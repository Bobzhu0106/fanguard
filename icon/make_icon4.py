# FanGuard icon — original design: deep ocean squircle, temperature ring, 4-blade turbine
import math
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

import os
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "AppIcon-1024.png")
S = 1024
SS = 2
W = S * SS
CX = CY = W / 2

def hexc(h):
    h = h.lstrip('#')
    return tuple(int(h[i:i+2], 16) for i in (0, 2, 4))

# ---------- squircle mask ----------
yy, xx = np.mgrid[0:W, 0:W].astype(np.float32)
A = 410 * SS
n = 5.0
nx = (xx - CX) / A
ny = (yy - CY) / A
sq = (np.abs(nx) ** n + np.abs(ny) ** n) <= 1.0
mask = Image.fromarray((sq * 255).astype(np.uint8), 'L')

# ---------- background gradient ----------
t = np.clip((xx * 0.62 + yy * 0.38) / W, 0, 1)[..., None]
c0 = np.array(hexc('#071A3D'), dtype=np.float32)
c1 = np.array(hexc('#0A3A63'), dtype=np.float32)
c2 = np.array(hexc('#0B7C8F'), dtype=np.float32)
tt = t[..., 0]
rgb = np.where(tt[..., None] < 0.55,
               c0 + (c1 - c0) * (tt[..., None] / 0.55),
               c1 + (c2 - c1) * ((tt[..., None] - 0.55) / 0.45))
# glow behind fan
d = np.sqrt((xx - CX) ** 2 + (yy - CY) ** 2) / (W * 0.46)
glow = np.clip(1 - d, 0, 1) ** 2.2
rgb = rgb + (np.array(hexc('#39E5FF'), dtype=np.float32) - rgb) * glow[..., None] * 0.42
# top-left soft light
d2 = np.sqrt((xx - W * 0.3) ** 2 + (yy - W * 0.18) ** 2) / (W * 0.5)
gl = np.clip(1 - d2, 0, 1) ** 2
rgb = rgb + (np.array([160, 225, 255], dtype=np.float32) - rgb) * gl[..., None] * 0.18
bg = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), 'RGB').convert('RGBA')

img = bg

def polar(r, a):
    return (CX + r * math.cos(a), CY + r * math.sin(a))

# ---------- temperature ring (proper band via numpy) ----------
R = 340 * SS
TH = 17 * SS
rr = np.sqrt((xx - CX) ** 2 + (yy - CY) ** 2)
ang = np.degrees(np.arctan2(yy - CY, xx - CX)) % 360.0
a0d, a1d = 128.0, 412.0          # 284° sweep, gap at top
inrange = ((ang - a0d) % 360.0) <= (a1d - a0d)
band = (rr >= R - TH / 2) & (rr <= R + TH / 2) & inrange
f = np.clip(((ang - a0d) % 360.0) / (a1d - a0d), 0, 1)
# cyan -> mint -> amber
ring_rgb = np.zeros((W, W, 3), np.float32)
for k, (col, stop) in enumerate([((34, 211, 238), 0.55), ((125, 243, 214), 0.55), ((251, 191, 36), 1.0)]):
    pass
cc1, cc2, cc3 = np.array([34, 211, 238], np.float32), np.array([125, 243, 214], np.float32), np.array([251, 191, 36], np.float32)
g1 = np.clip(f / 0.55, 0, 1)[..., None]
g2 = np.clip((f - 0.55) / 0.45, 0, 1)[..., None]
ring_rgb = np.where((f < 0.55)[..., None], cc1 * (1 - g1) + cc2 * g1, cc2 * (1 - g2) + cc3 * g2)
ring_alpha = (band.astype(np.float32) * 235).astype(np.uint8)
ring_layer = Image.fromarray(np.dstack([ring_rgb.astype(np.uint8), ring_alpha]), 'RGBA')
img = Image.alpha_composite(img, ring_layer)

# tiny ticks on the ring (subtle)
tick = Image.new('RGBA', (W, W), (0, 0, 0, 0))
tk = ImageDraw.Draw(tick)
for i in range(12):
    aa = math.radians(a0d + (a1d - a0d) * (i + 0.5) / 12)
    p1 = polar(R - TH * 0.45, aa); p2 = polar(R + TH * 0.45, aa)
    tk.line([p1, p2], fill=(255, 255, 255, 110), width=4 * SS)
img = Image.alpha_composite(img, tick)

# ---------- fan blade mask ----------
def blade_polygon(base, nblades=4):
    pts_l, pts_r = [], []
    N = 160
    for i in range(N + 1):
        tt = i / N
        r = (58 + (258 - 58) * tt) * SS
        ang = base + (math.radians(60) * tt)
        half = 0.39 * (math.sin(math.pi * tt) ** 0.75)
        pts_l.append(polar(r, ang - half))
        pts_r.append(polar(r, ang + half))
    return pts_l + pts_r[::-1]

blade_mask = Image.new('L', (W, W), 0)
bd = ImageDraw.Draw(blade_mask)
for k in range(4):
    bd.polygon(blade_polygon(k * math.pi / 2 + math.radians(-8)), fill=255)

# shadow
shadow = blade_mask.filter(ImageFilter.GaussianBlur(16 * SS))
shadow_img = Image.new('RGBA', (W, W), (0, 8, 20, 0))
shadow_img.putalpha(shadow.point(lambda v: int(v * 0.42)))
shadow_img = Image.eval(shadow_img, lambda v: v)
img = Image.alpha_composite(img, Image.composite(shadow_img, Image.new('RGBA', (W, W), (0, 0, 0, 0)), Image.new('L', (W, W), 255)).transform((W, W), Image.Transform.AFFINE, (1, 0, 0, 0, 1, -14 * SS)))

# blade fill gradient
grad = Image.new('RGBA', (W, W), (0, 0, 0, 0))
gx = np.linspace(0, 1, W)
gy = np.linspace(0, 1, W)
gyy, gxx = np.meshgrid(gy, gx, indexing='ij')
gg = np.clip((gxx * 0.25 + gyy * 0.75), 0, 1)
cA = np.array([255, 255, 255], dtype=np.float32)
cB = np.array([173, 240, 255], dtype=np.float32)
garr = (cA[None, None, :] * (1 - gg[..., None]) + cB[None, None, :] * gg[..., None]).astype(np.uint8)
grad = Image.fromarray(garr, 'RGB').convert('RGBA')
grad.putalpha(blade_mask)
img = Image.alpha_composite(img, grad)

# ---------- hub ----------
hub = Image.new('RGBA', (W, W), (0, 0, 0, 0))
hd = ImageDraw.Draw(hub)
RH = 64 * SS
hd.ellipse([CX - RH, CY - RH, CX + RH, CY + RH], fill=(240, 253, 255, 255))
for i in range(int(RH), 0, -2):
    f = i / RH
    c = (int(240 - (240 - 56) * f), int(253 - (253 - 200) * f), int(255 - (255 - 248) * f))
    hd.ellipse([CX - i, CY - i, CX + i, CY + i], fill=c + (255,))
# dark core
RC = 25 * SS
hd.ellipse([CX - RC, CY - RC, CX + RC, CY + RC], fill=(8, 34, 58, 255))
hd.ellipse([CX - RC * 0.42, CY - RC * 0.42, CX + RC * 0.42, CY + RC * 0.42], fill=(56, 189, 248, 255))
img = Image.alpha_composite(img, hub)

# ---------- rim highlight ----------
rim = Image.new('RGBA', (W, W), (0, 0, 0, 0))
rdr = ImageDraw.Draw(rim)
# use squircle outline via mask difference: simple ellipse-ish highlight stroke follows superellipse via numpy edge
mask_np = np.array(mask).astype(np.float32)
# edge = mask - eroded mask
er = Image.fromarray((sq * 255).astype(np.uint8)).filter(ImageFilter.MinFilter(17))
edge = np.clip(mask_np - np.array(er).astype(np.float32), 0, 255).astype(np.uint8)
rim.putalpha(Image.fromarray((edge * 0.22).astype(np.uint8), 'L'))
img = Image.alpha_composite(img, rim)

# ---------- apply squircle mask & downscale ----------
alpha = img.getchannel('A')
finala = Image.composite(alpha, Image.new('L', (W, W), 0), mask)
img.putalpha(finala)
img = img.resize((S, S), Image.LANCZOS)
img.save(OUT)
print('saved', OUT)
