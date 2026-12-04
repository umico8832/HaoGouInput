import sys, math
import numpy as np
from PIL import Image

def load(p):
    a = np.asarray(Image.open(p).convert("RGBA")).astype(float)
    return a

def design(Y, X):
    return np.stack([np.ones_like(X), X, Y], -1)

def fit(vals, X, Y):
    A = design(Y, X)
    coef, *_ = np.linalg.lstsq(A, vals, rcond=None)
    return coef

def make(src, dark, out, params):
    img = load(src); h, w = img.shape[:2]
    al = img[..., 3] / 255.0
    rgb = img[..., :3]
    G = rgb[..., 1]
    Y, X = np.mgrid[0:h, 0:w].astype(float)
    hi, lo = (190, 125) if dark else (250, 222)
    nz = al > 0
    pad = np.pad(nz, 1)
    interior = np.ones_like(nz)
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            interior &= pad[1+dy:1+dy+h, 1+dx:1+dx+w]
    sc = (G >= hi) & nz
    bg = (G <= lo) & interior
    # erode S core by one pixel to avoid antialiased edges
    ps = np.pad(sc, 1); score = sc.copy()
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            score &= ps[1+dy:1+dy+h, 1+dx:1+dx+w]
    pb = np.pad(bg, 1); bcore = bg.copy()
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            bcore &= pb[1+dy:1+dy+h, 1+dx:1+dx+w]
    def model(mask):
        cols = [fit(rgb[..., k][mask], X[mask], Y[mask]) for k in range(3)]
        cols.append(fit(al[mask], X[mask], Y[mask]))
        A = design(Y, X)
        return np.stack([A @ c for c in cols], -1)
    Fb = model(bcore); Fs = model(score)
    Fb[..., :3] = Fb[..., :3].clip(0, 255); Fs[..., :3] = Fs[..., :3].clip(0, 255)
    Fb[..., 3] = Fb[..., 3].clip(0.001, 1); Fs[..., 3] = Fs[..., 3].clip(0.001, 1)
    Pb = np.concatenate([Fb[..., :3] * Fb[..., 3:4], Fb[..., 3:4] * 255], -1)
    Ps = np.concatenate([Fs[..., :3] * Fs[..., 3:4], Fs[..., 3:4] * 255], -1)
    P = np.concatenate([rgb * al[..., None], al[..., None] * 255], -1)
    D = Ps - Pb
    c = ((P - Pb) * D).sum(-1) / (D * D).sum(-1)
    c = c.clip(0, 1); c[~nz] = 0
    m = np.where(c > 0.05, 1.0, (al / Fb[..., 3]).clip(0, 1))
    m = np.where(interior, 1.0, m)
    # rotation from left edge of the square
    rows, xs = [], []
    for y in range(int(h * 0.15), int(h * 0.85)):
        idx = np.where(al[y] > 0.5 * Fb[y, :, 3])[0]
        if len(idx): rows.append(y); xs.append(idx[0])
    slope = np.polyfit(rows, xs, 1)[0]
    th = math.atan(slope)
    cx, cy = w / 2, h / 2
    def to_uv(x, y):
        dx, dy = x - cx, y - cy
        return dx * math.cos(th) - dy * math.sin(th), dx * math.sin(th) + dy * math.cos(th)
    sx, sy = np.where(c.T > 0.5)
    u, v = to_uv(sx.astype(float), sy.astype(float))
    u0, u1 = np.percentile(u, 2), np.percentile(u, 98)
    v0, v1 = np.percentile(v, 2), np.percentile(v, 98)
    # stroke: median vertical run of S along the S's center column band
    runs = []
    for xx in range(w):
        col = c[:, xx] > 0.5; r = 0
        for val in list(col) + [False]:
            if val: r += 1
            elif r: runs.append(r); r = 0
    stroke = float(np.median(runs)) * math.cos(th)
    hh = (v1 - v0) * params["height"]
    ww = hh * params["aspect"]
    sw = stroke * params["stroke"]
    uc = (u0 + u1) / 2 + params["du"] * w; vc = (v0 + v1) / 2 + params["dv"] * h
    L, R, T, Bt = uc - ww / 2, uc + ww / 2, vc - hh / 2, vc + hh / 2
    cb = sw * params["bar"]
    rad = sw * 0.22
    def inside_rect(uu, vv, l, r_, t, b):
        # rounded rectangle
        qx = np.maximum(np.maximum(l + rad - uu, uu - (r_ - rad)), 0)
        qy = np.maximum(np.maximum(t + rad - vv, vv - (b - rad)), 0)
        return (uu >= l) & (uu <= r_) & (vv >= t) & (vv <= b) & (qx * qx + qy * qy <= rad * rad)
    ss = 8
    yy, xx = np.mgrid[0:h * ss, 0:w * ss].astype(float)
    xx = (xx + 0.5) / ss; yy = (yy + 0.5) / ss
    uu, vv = to_uv(xx, yy)
    Hm = inside_rect(uu, vv, L, L + sw, T, Bt) | inside_rect(uu, vv, R - sw, R, T, Bt) | inside_rect(uu, vv, L + sw * 0.5, R - sw * 0.5, vc - cb / 2, vc + cb / 2)
    hcov = Hm.reshape(h, ss, w, ss).mean((1, 3))
    NP = m[..., None] * (Pb * (1 - hcov[..., None]) + Ps * hcov[..., None])
    a2 = NP[..., 3] / 255
    rgb2 = np.where(a2[..., None] > 0, NP[..., :3] / np.maximum(a2[..., None], 1e-6), 0)
    outimg = np.concatenate([rgb2, a2[..., None] * 255], -1).round().clip(0, 255).astype(np.uint8)
    Image.fromarray(outimg, "RGBA").save(out)
    print(out, "theta(deg)=%.1f" % math.degrees(th), "S box u=%.1f..%.1f v=%.1f..%.1f stroke=%.1f" % (u0, u1, v0, v1, stroke), "maxerr_bg=%.1f" % np.abs((P - (m[..., None] * (Pb * (1 - c[..., None]) + Ps * c[..., None])))).max())
    return outimg

def half(src2x, out1x, size):
    a = np.asarray(Image.open(src2x).convert("RGBA")).astype(float)
    P = a.copy(); P[..., :3] *= a[..., 3:4] / 255
    h, w = a.shape[:2]
    P = P[:h // 2 * 2, :w // 2 * 2].reshape(h // 2, 2, w // 2, 2, 4).mean((1, 3))
    al = P[..., 3:4] / 255
    rgb = np.where(al > 0, P[..., :3] / np.maximum(al, 1e-6), 0)
    o = np.concatenate([rgb, P[..., 3:4]], -1).round().clip(0, 255).astype(np.uint8)
    im = Image.fromarray(o, "RGBA")
    if im.size != size: im = im.crop((0, 0) + size)
    im.save(out1x)

if __name__ == "__main__":
    import json
    params = json.loads(sys.argv[1]) if len(sys.argv) > 1 else {}
    p = {"height": 0.95, "aspect": 0.86, "stroke": 1.0, "bar": 0.85, "du": 0.0, "dv": 0.0}; p.update(params)
    import os
    os.makedirs("out", exist_ok=True)
    for d in ["Skin", "SkinDark"]:
        for v in ["chars_0", "chars_0_10"]:
            make("src/%s_%s@2x.png" % (d, v), d == "SkinDark", "out/%s_%s@2x.png" % (d, v), p)
            one = Image.open("src/%s_%s.png" % (d, v)).size
            half("out/%s_%s@2x.png" % (d, v), "out/%s_%s.png" % (d, v), one)
