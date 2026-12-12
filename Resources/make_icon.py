"""Chartizer app icon v3: photoreal-ish exploding bank, mushroom cloud, dangling BANK sign.
Usage: python make_icon.py OUT.png   (needs pillow + numpy)"""
import math, random, sys, os
import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

S = 1024
random.seed(7)
R = np.random.default_rng(7)
Y, X = np.mgrid[0:S, 0:S].astype(np.float32)
FIRE = (512.0, 330.0)  # light source: fireball inside the cap


def fbm(w, h, octaves=6, seed=0, base=4):
    r = np.random.default_rng(seed)
    out = np.zeros((h, w), np.float32); amp = 1.0; tot = 0
    for o in range(octaves):
        n = base * 2 ** o
        g = (r.random((n + 1, n + 1)) * 255).astype(np.uint8)
        out += np.asarray(Image.fromarray(g).resize((w, h), Image.BICUBIC), np.float32) / 255 * amp
        tot += amp; amp *= 0.5
    return out / tot


def font(size):
    for p in ["/System/Library/Fonts/Supplemental/Times New Roman Bold.ttf",
              "/System/Library/Fonts/Supplemental/Georgia Bold.ttf",
              "/Library/Fonts/Times New Roman Bold.ttf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSerif-Bold.ttf"]:
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


# ---------------- sky ----------------
t = Y / S
img = np.zeros((S, S, 3), np.float32)
for c, (a, b, d, e) in enumerate([(10, 40, 150, 235), (10, 18, 50, 120), (16, 20, 30, 40)]):
    img[..., c] = np.interp(t, [0, 0.45, 0.66, 0.78], [a, b, d, e])
haze = fbm(S, S, 6, 2)
img *= (0.85 + 0.3 * haze)[..., None]

# ---------------- mushroom cloud from lit spherical puffs ----------------
puffs = []
def ring(cx, cy, rx, ry, n, rmin, rmax, z):
    for _ in range(n):
        a = random.uniform(0, 2 * math.pi); k = math.sqrt(random.random())
        puffs.append((cx + math.cos(a) * rx * k, cy + math.sin(a) * ry * k, random.uniform(rmin, rmax), z + random.random()))
ring(512, 250, 250, 95, 700, 14, 40, 0)      # cap
ring(512, 330, 300, 55, 400, 12, 32, 1)      # rolled underside / torus
ring(512, 190, 170, 65, 300, 14, 36, -1)     # crown
for i in range(450):                          # stem
    yy = random.uniform(360, 770); w = 44 + (yy - 360) * 0.07
    puffs.append((512 + random.uniform(-w, w) + 10 * math.sin(yy / 50), yy, random.uniform(10, 26), 2 + random.random()))
ring(512, 775, 440, 40, 700, 10, 30, 3)      # base surge
puffs.sort(key=lambda p: p[3])

grain = fbm(S, S, 8, 5, base=16)
for (px, py, pr, pz) in puffs:
    x0, x1 = int(max(px - pr, 0)), int(min(px + pr + 1, S)); y0, y1 = int(max(py - pr, 0)), int(min(py + pr + 1, S))
    xs, ys = X[y0:y1, x0:x1], Y[y0:y1, x0:x1]
    dx, dy = (xs - px) / pr, (ys - py) / pr
    d2 = dx * dx + dy * dy
    rough = grain[y0:y1, x0:x1]
    inside = d2 < (0.6 + 0.8 * rough)
    if not inside.any():
        continue
    nz = np.sqrt(np.clip(1 - d2, 0, 1))
    # light from fireball (toward it) and from the sky (up)
    lx, ly = FIRE[0] - px, FIRE[1] - py; ll = math.hypot(lx, ly) + 1e-3; lx, ly = lx / ll, ly / ll
    dist = math.hypot(px - FIRE[0], py - FIRE[1])
    fire_k = max(0.0, 1 - dist / 470) ** 1.2
    diff = np.clip(dx * lx + dy * ly + 0.35 * nz, 0, 1)
    sky = np.clip(-dy * 0.6 + 0.4 * nz, 0, 1)
    smoke = np.array([110, 88, 78]) * (0.3 + 0.55 * sky[..., None]) * (0.6 + 0.8 * rough[..., None])
    hot = np.array([255, 170, 70]) * (diff[..., None] ** 1.4) * fire_k * 1.6
    core = np.array([255, 235, 170]) * (fire_k ** 3) * nz[..., None] * 0.9
    col = smoke + hot + core
    a = np.clip((1 - d2 / (0.6 + 0.8 * rough)) * 3, 0, 1)[..., None] * 0.9
    img[y0:y1, x0:x1] = img[y0:y1, x0:x1] * (1 - a) + col * a

detail = fbm(S, S, 8, 31, base=32)
img *= (0.88 + 0.24 * detail)[..., None]
img = np.asarray(Image.fromarray(np.clip(img,0,255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(0.7)), np.float32)
# bloom around fireball
g = np.clip(1 - np.hypot((X - 512) / 360, (Y - 330) / 300), 0, 1) ** 2.2
img += np.stack([255 * g, 140 * g, 50 * g], -1) * 0.55

# ground: dark rubble plain with perspective noise, lit near the blast
gm = Y > 780
gn = fbm(S, S, 7, 13, base=6)
gl = np.clip(1 - np.abs(X - 512) / 600, 0, 1) * np.clip(1 - (Y - 780) / 260, 0, 1)
groundc = np.stack([40 + 90 * gl, 28 + 45 * gl, 22 + 20 * gl], -1) * (0.6 + 0.8 * gn[..., None])
img[gm] = groundc[gm]
im = Image.fromarray(np.clip(img, 0, 255).astype(np.uint8)).convert("RGBA")


# ---------------- stone pieces ----------------
def stone_tex(w, h, seed, tint=(205, 192, 172)):
    n = fbm(w, h, 6, seed, base=3)
    n2 = fbm(w, h, 4, seed + 1, base=12)
    v = 0.7 + 0.45 * n + 0.15 * (n2 - 0.5)
    rgb = np.stack([tint[0] * v, tint[1] * v, tint[2] * v], -1)
    # soot from bottom
    soot = np.clip(np.linspace(-0.2, 0.6, h)[:, None] + (n2 - 0.5), 0, 1) * 0.55
    rgb *= (1 - soot[..., None])
    return rgb


def cracks(rgb, seed, k=3):
    im_ = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8)); d = ImageDraw.Draw(im_)
    r = random.Random(seed); h, w = rgb.shape[:2]
    for _ in range(k):
        x, y = r.uniform(0, w), r.uniform(0, h); pts = [(x, y)]
        for _ in range(r.randint(4, 9)):
            x += r.uniform(-w * 0.15, w * 0.15); y += r.uniform(-h * 0.2, h * 0.2); pts.append((x, y))
        d.line(pts, fill=(25, 20, 18), width=max(1, int(min(w, h) / 40)))
    return np.asarray(im_, np.float32)


def column(w, h, seed, broken=False):
    rgb = stone_tex(w, h, seed)
    u = np.linspace(-1, 1, w)[None, :]
    cyl = np.sqrt(np.clip(1 - u ** 2, 0, 1))
    flutes = 0.82 + 0.18 * np.cos(u * math.pi * 5) ** 2
    rgb *= (0.35 + 0.75 * cyl * flutes)[..., None]
    rgb = cracks(rgb, seed, 2)
    a = np.full((h, w), 255, np.uint8)
    pil = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8)).convert("RGBA")
    m = Image.new("L", (w, h), 255)
    if broken:  # jagged top
        r = random.Random(seed); pts = [(0, h)]
        for i in range(9):
            pts.append((w * i / 8, r.uniform(0, h * 0.12)))
        pts += [(w, h)]
        m = Image.new("L", (w, h), 0); ImageDraw.Draw(m).polygon(pts, fill=255)
    pil.putalpha(m)
    return pil


def block(w, h, seed, shade_top=True):
    rgb = stone_tex(w, h, seed)
    v = np.linspace(1.15, 0.55, h)[:, None] if shade_top else 1
    rgb *= np.broadcast_to(np.asarray(v, np.float32), (h, w))[..., None] if shade_top else 1
    # moulding lines
    for f in (0.18, 0.3, 0.82):
        yy = int(h * f); rgb[yy:yy + 2] *= 0.45
    rgb = cracks(rgb, seed, 2)
    p = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8)).convert("RGBA")
    return p


def jag(p, side, seed):
    """break one end of a piece with a jagged edge"""
    w, h = p.size; r = random.Random(seed)
    m = Image.new("L", (w, h), 0)
    xs = [w - r.uniform(0, w * 0.1) for _ in range(7)] if side == "r" else [r.uniform(0, w * 0.1) for _ in range(7)]
    if side == "r":
        pts = [(0, 0)] + [(xs[i], h * i / 6) for i in range(7)] + [(0, h)]
    else:
        pts = [(w, 0)] + [(xs[i], h * i / 6) for i in range(7)] + [(w, h)]
    ImageDraw.Draw(m).polygon(pts, fill=255)
    a = np.minimum(np.asarray(p.split()[3]), np.asarray(m)); p.putalpha(Image.fromarray(a)); return p


def place(piece, cx, cy, rot):
    """rotate, add warm rim light facing the fireball, ambient occlusion shadow, composite"""
    piece = piece.rotate(rot, expand=True, resample=Image.BICUBIC)
    w, h = piece.size; x0, y0 = int(cx - w / 2), int(cy - h / 2)
    a = np.asarray(piece.split()[3], np.float32) / 255
    lx, ly = FIRE[0] - cx, FIRE[1] - cy; ll = math.hypot(lx, ly) + 1e-3
    ox, oy = int(round(lx / ll * 7)), int(round(ly / ll * 7))
    sh = np.roll(np.roll(a, -oy, 0), -ox, 1)
    rim = np.clip(a - sh, 0, 1)
    rim = np.asarray(Image.fromarray((rim * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(2.5)), np.float32) / 255 * a
    arr = np.asarray(piece, np.float32)
    k = max(0.25, 1 - math.hypot(cx - FIRE[0], cy - FIRE[1]) / 900)
    # backlit: darken the front face a bit, then add rim
    arr[..., :3] *= 0.78
    arr[..., :3] += np.stack([255 * rim, 150 * rim, 70 * rim], -1) * 1.3 * k
    piece = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))
    # soft contact shadow
    shadow = Image.new("RGBA", piece.size, (0, 0, 0, 0)); shadow.putalpha(piece.split()[3].point(lambda v: v * 0.45))
    im.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(8)), (x0 + 6, y0 + 10))
    im.alpha_composite(piece, (x0, y0))


# ground shadow under the building
shd = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shd).ellipse([170, 850, 854, 960], fill=(0, 0, 0, 150))
im.alpha_composite(shd.filter(ImageFilter.GaussianBlur(20)))

# steps (stylobate)
for k, (w, h) in enumerate([(660, 26), (620, 24), (580, 22)]):
    place(block(w, h, 40 + k), 512, 902 - k * 24, 0)

# columns: outer intact but leaning, inner broken
for k, (dx, h, rot, br) in enumerate([(-235, 280, 3, False), (-85, 200, 7, True), (90, 185, -9, True), (238, 280, -4, False)]):
    cy = 866 - h / 2 - (0 if not br else 0)
    place(column(54, h, 60 + k, br), 512 + dx + (rot * -1.6), cy, rot)
    if not br:  # capital block on top of each intact column
        place(block(78, 22, 70 + k), 512 + dx + rot * -4.5, 866 - h - 8, rot)

# entablature split in two, right half lifting away
left = jag(block(290, 58, 81), "r", 1)
right = jag(block(290, 58, 82), "l", 2)
place(left, 372, 560, 5)
place(right, 662, 536, -14)
# pediment halves
def pediment(w, h, seed, side):
    p = block(w, h, seed, shade_top=False)
    m = Image.new("L", (w, h), 0)
    ImageDraw.Draw(m).polygon([(0, h), (w, h), (w, 0)] if side == "l" else [(0, h), (w, h), (0, 0)], fill=255)
    p.putalpha(m); return p
place(pediment(270, 105, 91, "l"), 362, 478, 9)
place(pediment(270, 105, 92, "r"), 690, 440, -22)

# ---------------- BANK sign: hanging by one chain, snapped on the other side ----------------
SW, SH = 300, 92
sign = stone_tex(SW, SH, 120, tint=(190, 170, 120))  # bronze-ish plaque
u = np.linspace(0, 1, SH)[:, None]
sign *= (1.15 - 0.5 * u)[..., None]
sign = cracks(sign, 121, 1)
sp = Image.fromarray(np.clip(sign, 0, 255).astype(np.uint8)).convert("RGBA")
sd = ImageDraw.Draw(sp)
sd.rectangle([5, 5, SW - 6, SH - 6], outline=(70, 55, 35, 255), width=4)
f = font(70)
tw = sd.textlength("BANK", font=f)
tx, ty = (SW - tw) / 2, (SH - 70) / 2 - 8
sd.text((tx + 2, ty + 3), "BANK", font=f, fill=(255, 225, 160, 255))   # bevel highlight
sd.text((tx, ty), "BANK", font=f, fill=(35, 26, 18, 255))              # engraved
# crack through the sign and the right corner snapping off
m = Image.new("L", (SW, SH), 255)
kx = tx + sd.textlength('BAN', font=f) + 2
brk = [(kx + 6, 0), (kx - 4, SH * 0.3), (kx + 8, SH * 0.55), (kx, SH)]
ImageDraw.Draw(m).polygon([(SW, 0)] + brk[::-1][::-1] + [(SW, SH)], fill=0)
ImageDraw.Draw(m).polygon([brk[0], brk[1], brk[2], brk[3], (SW, SH), (SW, 0)], fill=0)
main = sp.copy(); main.putalpha(Image.fromarray(np.minimum(np.asarray(sp.split()[3]), np.asarray(m))))
chunk = sp.copy(); chunk.putalpha(Image.fromarray(np.minimum(np.asarray(sp.split()[3]), 255 - np.asarray(m))))
chunk = chunk.crop((int(kx - 10), 0, SW, SH))

# chain from left entablature down to sign's left end
d = ImageDraw.Draw(im)
anchor = (300, 588)
sign_rot = -28
scx, scy = 412, 668
# left-top corner of the rotated sign (approx) for the chain end
ang = math.radians(-sign_rot)
lx = scx - SW / 2 * math.cos(ang) + SH / 2 * math.sin(ang)
ly = scy - SW / 2 * math.sin(ang) - SH / 2 * math.cos(ang)
for i in range(9):
    tt = i / 8; px = anchor[0] + (lx + 14 - anchor[0]) * tt; py = anchor[1] + (ly + 6 - anchor[1]) * tt
    d.ellipse([px - 6, py - 4, px + 6, py + 4], outline=(60, 50, 45, 255), width=3)
    d.arc([px - 6, py - 4, px + 6, py + 4], 200, 330, fill=(255, 170, 90, 255), width=2)
# broken chain dangling from the right side
for i in range(4):
    px, py = 470 + i * 2, 578 + i * 9
    d.ellipse([px - 5, py - 4, px + 5, py + 4], outline=(60, 50, 45, 255), width=3)
place(main, scx, scy, sign_rot)
place(chunk, 585, 745, -38)

# ---------------- debris, embers, dust ----------------
deb = Image.new("RGBA", (S, S), (0, 0, 0, 0)); dd = ImageDraw.Draw(deb)
for _ in range(40):
    a = random.uniform(math.pi * 1.05, math.pi * 1.95); r = random.uniform(150, 440)
    px, py = 512 + math.cos(a) * r, 720 + math.sin(a) * r * 0.85
    s = random.uniform(4, 15); n = random.randint(4, 7)
    pts = [(px + math.cos(k * 2 * math.pi / n + a) * s * random.uniform(0.5, 1.1),
            py + math.sin(k * 2 * math.pi / n + a) * s * random.uniform(0.5, 1.1)) for k in range(n)]
    v = random.randint(40, 120); dd.polygon(pts, fill=(v + 20, v, v - 15, 255))
    dd.line([pts[0], pts[1]], fill=(255, 160, 80, 255), width=2)
im.alpha_composite(deb)
emb = Image.new("RGBA", (S, S), (0, 0, 0, 0)); ed = ImageDraw.Draw(emb)
for _ in range(90):
    px, py = random.gauss(512, 230), random.uniform(250, 820); r = random.uniform(1, 3)
    ed.ellipse([px - r, py - r, px + r, py + r], fill=(255, random.randint(150, 220), 90, random.randint(120, 230)))
im.alpha_composite(emb.filter(ImageFilter.GaussianBlur(0.8)))
dust = Image.new("RGBA", (S, S), (0, 0, 0, 0)); ud = ImageDraw.Draw(dust)
for _ in range(70):
    px = random.uniform(120, 904); py = random.uniform(870, 960); r = random.uniform(30, 80); gg = random.randint(55, 100)
    ud.ellipse([px - r, py - r * 0.5, px + r, py + r * 0.5], fill=(gg + 45, gg + 15, gg - 5, 150))
im.alpha_composite(dust.filter(ImageFilter.GaussianBlur(12)))

# ---------------- grade: bloom, vignette, grain ----------------
arr = np.asarray(im, np.float32)[..., :3]
bright = np.clip(arr - 170, 0, 255)
bloom = np.asarray(Image.fromarray(bright.astype(np.uint8)).filter(ImageFilter.GaussianBlur(22)), np.float32)
arr += bloom * 0.8
v = np.clip(1 - (((X - 512) / (S * 0.72)) ** 2 + ((Y - 540) / (S * 0.72)) ** 2), 0, 1) ** 0.6
arr *= (0.45 + 0.55 * v)[..., None]
arr += R.normal(0, 4, (S, S, 1))
arr = 255 * (1 - np.exp(-arr / 200))  # filmic tone curve
im = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8)).convert("RGBA")

# ---------------- macOS squircle ----------------
m = 100
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([m, m, S - m, S - m], radius=185, fill=255)
scaled = im.resize((S - 2 * m, S - 2 * m), Image.LANCZOS)
tmp = Image.new("RGBA", (S, S), (0, 0, 0, 0)); tmp.paste(scaled, (m, m))
out = Image.new("RGBA", (S, S), (0, 0, 0, 0)); out.paste(tmp, (0, 0), mask)
sh = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(sh).rounded_rectangle([m, m + 14, S - m, S - m + 14], radius=185, fill=(0, 0, 0, 110))
final = Image.alpha_composite(sh.filter(ImageFilter.GaussianBlur(18)), out)
final.save(sys.argv[1] if len(sys.argv) > 1 else "/tmp/chartizer_icon_1024.png")
