"""Structural features (FFT anisotropy, color clusters, blobs, edges) + fused classifier evaluation."""
import json, os, sys, time
import numpy as np, cv2
from sklearn.linear_model import LogisticRegression
from sklearn.ensemble import RandomForestClassifier, GradientBoostingClassifier
from sklearn.neural_network import MLPClassifier
from sklearn.preprocessing import StandardScaler
from sklearn.pipeline import make_pipeline
from sklearn.model_selection import StratifiedKFold, cross_val_score
from PIL import Image
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from eval import load_jsonl, unit, prototypes, CLASSES, report

ROOT = os.path.dirname(os.path.abspath(__file__))
S = 256

def prep(img):
    h, w = img.shape[:2]; s = min(h, w); y0 = (h - s) // 2; x0 = (w - s) // 2
    img = img[y0:y0 + s, x0:x0 + s]
    return cv2.resize(img, (S, S), interpolation=cv2.INTER_AREA)

def fft_sector(F, band, o, a0, a1):
    return F[band & (o >= a0) & (o < a1)].sum()

def feats(img):
    img = prep(img)
    lab = cv2.cvtColor(img, cv2.COLOR_RGB2LAB).astype(np.float32)
    L, a, b = lab[..., 0], lab[..., 1], lab[..., 2]
    chroma = np.sqrt((a - 128) ** 2 + (b - 128) ** 2)
    f = {}
    f["chroma_mean"] = float(chroma.mean()); f["chroma_std"] = float(chroma.std()); f["L_std"] = float(L.std())
    # color clusters
    pix = lab.reshape(-1, 3)[::5].astype(np.float32)
    K = 6
    _, labels, centers = cv2.kmeans(pix, K, None, (cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 25, 0.5), 3, cv2.KMEANS_PP_CENTERS)
    counts = np.bincount(labels.ravel(), minlength=K) / len(labels)
    order = np.argsort(-counts); centers = centers[order]; counts = counts[order]
    ncol = 0
    for i in range(K):
        if counts[i] < 0.05: continue
        if all(np.linalg.norm(centers[i] - centers[j]) > 18 for j in range(i)): ncol += 1
    f["n_colors"] = ncol
    # edges on L
    Lb = cv2.GaussianBlur(L, (3, 3), 0)
    gx = cv2.Sobel(Lb, cv2.CV_32F, 1, 0, ksize=3); gy = cv2.Sobel(Lb, cv2.CV_32F, 0, 1, ksize=3)
    mag = np.sqrt(gx * gx + gy * gy); f["edge_density"] = float((mag > 80).mean()); f["edge_mean"] = float(mag.mean())
    # FFT anisotropy
    yy, xx = np.indices((S, S)); r = np.sqrt((yy - S/2) ** 2 + (xx - S/2) ** 2); ang = np.arctan2(yy - S/2, xx - S/2)
    o = np.abs(ang) % np.pi; band = (r > 6) & (r < 110)
    win = np.outer(np.hanning(S), np.hanning(S)).astype(np.float32)
    d2r = np.deg2rad
    for name, ch in (("L", Lb), ("C", cv2.GaussianBlur(chroma, (3, 3), 0))):
        x = (ch - ch.mean()) * win
        F = np.fft.fftshift(np.abs(np.fft.fft2(x)) ** 2)
        tot = F[band].sum() + 1e-9
        f[f"{name}_fft_h"] = float(fft_sector(F, band, o, 0, d2r(8)) + fft_sector(F, band, o, np.pi - d2r(8), np.pi)) / tot
        f[f"{name}_fft_v"] = float(fft_sector(F, band, o, np.pi/2 - d2r(8), np.pi/2 + d2r(8))) / tot
        f[f"{name}_fft_d"] = float(fft_sector(F, band, o, np.pi/4 - d2r(8), np.pi/4 + d2r(8)) + fft_sector(F, band, o, 3*np.pi/4 - d2r(8), 3*np.pi/4 + d2r(8))) / tot
        f[f"{name}_fft_peak"] = float(F[band].max() / (F[band].mean() + 1e-9))
        f[f"{name}_fft_aniso"] = float(max(f[f"{name}_fft_h"], f[f"{name}_fft_v"]) / (min(f[f"{name}_fft_h"], f[f"{name}_fft_v"]) + 1e-6))
    # blobs vs dominant color
    dom = centers[0]
    d = np.sqrt(((lab - dom) ** 2).sum(-1)); mask = (d > 28).astype(np.uint8)
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8))
    n, lbl, stats, cent = cv2.connectedComponentsWithStats(mask, 8)
    areas = stats[1:, cv2.CC_STAT_AREA]; areas = areas[areas > 40]
    f["blob_frac"] = float(mask.mean()); f["blob_count"] = float(len(areas))
    if len(areas) >= 3:
        f["blob_cvr"] = float(areas.std() / areas.mean())
        perims = np.array([cv2.arcLength(contours[c], True) for c in range(1, n)]) if False else None
        f["blob_small_frac"] = float((areas < 400).mean())
    else:
        f["blob_cvr"] = 0.0; f["blob_small_frac"] = 0.0
    # hue spread of colored pixels (floral/print have many hues)
    hsv = cv2.cvtColor(img, cv2.COLOR_RGB2HSV).astype(np.float32)
    sat = hsv[..., 1]; f["sat_mean"] = float(sat.mean()); f["sat_std"] = float(sat.std())
    colored = sat > 40
    if colored.sum() > 200:
        hh = hsv[..., 0][colored] * 2.0  # 0..360
        # circular hue std
        ang = hh * np.pi / 180; R = np.sqrt(np.cos(ang).mean() ** 2 + np.sin(ang).mean() ** 2)
        f["hue_R"] = float(R); f["hue_circ_std"] = float(np.sqrt(-2 * np.log(max(R, 1e-6))))
        # multi-hue: histogram entropy
        hist = np.histogram(hh, bins=12, range=(0, 360))[0].astype(np.float64); p = hist / hist.sum()
        f["hue_entropy"] = float(-(p[p > 0] * np.log(p[p > 0])).sum())
    else:
        f["hue_R"] = 1.0; f["hue_circ_std"] = 0.0; f["hue_entropy"] = 0.0
    return f

def build():
    rows = load_jsonl(os.path.join(ROOT, "emb_s1_cc.jsonl"))
    files = [(r["cls"], r["file"]) for r in rows]
    cache = os.path.join(ROOT, "struct_feats.json")
    if os.path.exists(cache):
        F = json.load(open(cache))
        if len(F) == len(files): return F, files
    F = []
    t0 = time.time()
    for i, (cls, fn) in enumerate(files):
        img = np.array(Image.open(os.path.join(ROOT, "fabric_clean", cls, fn)).convert("RGB"))
        F.append(feats(img))
        if i % 50 == 0: print(f"  {i}/{len(files)} {time.time()-t0:.0f}s", file=sys.stderr)
    json.dump(F, open(cache, "w"), default=float)
    return F, files

if __name__ == "__main__":
    F, files = build()
    names = list(F[0].keys()); Xs = np.array([[f[n] for n in names] for f in F])
    print("features:", len(names))
    for model in ("s0", "s1"):
        rows = load_jsonl(os.path.join(ROOT, f"emb_{model}_cc.jsonl"))
        Xe = unit(np.array([r["emb"] for r in rows]))
        P = prototypes(os.path.join(ROOT, f"text_{model}.jsonl"))
        sims = Xe @ P.T * 100.0
        y = np.array([CLASSES.index(r["cls"]) for r in rows])
        cv = StratifiedKFold(5, shuffle=True, random_state=0)
        print(f"\n===== {model.upper()} =====")
        report(f"{model} zero-shot", y, sims.argmax(1))
        sc = cross_val_score(LogisticRegression(C=0.3, max_iter=3000), sims, y, cv=cv); print(f"calibrated ZS (LR on sims): {sc.mean()*100:.1f} ± {sc.std()*100:.1f}")
        sc = cross_val_score(LogisticRegression(C=3.0, max_iter=3000), Xe, y, cv=cv); print(f"probe (LR on emb):          {sc.mean()*100:.1f} ± {sc.std()*100:.1f}")
        sc = cross_val_score(make_pipeline(StandardScaler(), LogisticRegression(C=1.0, max_iter=5000)), Xs, y, cv=cv); print(f"structural only (LR):       {sc.mean()*100:.1f} ± {sc.std()*100:.1f}")
        sc = cross_val_score(RandomForestClassifier(400, random_state=0), Xs, y, cv=cv); print(f"structural only (RF):       {sc.mean()*100:.1f} ± {sc.std()*100:.1f}")
        Xf = np.hstack([sims, Xs])
        sc = cross_val_score(make_pipeline(StandardScaler(), LogisticRegression(C=1.0, max_iter=5000)), Xf, y, cv=cv); print(f"FUSED sims+struct (LR):     {sc.mean()*100:.1f} ± {sc.std()*100:.1f}")
        sc = cross_val_score(RandomForestClassifier(400, random_state=0), Xf, y, cv=cv); print(f"FUSED sims+struct (RF):     {sc.mean()*100:.1f} ± {sc.std()*100:.1f}")
        Xa = np.hstack([sims, Xe, Xs])
        sc = cross_val_score(make_pipeline(StandardScaler(), MLPClassifier((64,), alpha=1e-2, max_iter=2000, random_state=0)), Xa, y, cv=cv); print(f"FUSED emb+sims+struct (MLP):{sc.mean()*100:.1f} ± {sc.std()*100:.1f}")
        sc = cross_val_score(make_pipeline(StandardScaler(), LogisticRegression(C=3.0, max_iter=5000)), Xa, y, cv=cv); print(f"FUSED emb+sims+struct (LR): {sc.mean()*100:.1f} ± {sc.std()*100:.1f}")
