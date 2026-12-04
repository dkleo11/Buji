"""CLIP relevance filter (OpenCLIP ViT-B-16, laion2b_s34b_b88k) — QC step 4.

7 class prototypes + 8 negative prototypes; softmax over all 15.
Pass rule: target class top-1 with p>=T1, or top-2 with p>=T2.
Thresholds are calibrated on the verified fabric_clean set (>=92% recall, as strict as possible).
"""
import hashlib
import json
import os

import numpy as np
import torch
from PIL import Image

import common as C

MODEL = "ViT-B-16"
PRETRAINED = "laion2b_s34b_b88k"
CACHE = os.path.join(C.DATA, "qc_cache", "clip_v4.jsonl")  # bump when prompts/prototypes change
THRESH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "thresholds.json")
CLEAN = "/Users/leo/Desktop/布迹/ml/pattern_lab/fabric_clean"
K_SUB = 3   # sub-prototypes per class (k-means over verified images)
ALPHA = 0.3  # weight of text prototype vs verified-image centre inside each sub-prototype
DEVICE = "mps" if torch.backends.mps.is_available() else "cpu"

TEMPLATES = ["a close-up photo of {}.", "a flat lay of {}.", "{} fabric texture.", "a photo of a {} swatch.", "{}."]
CLASS_PHRASES = {
    "solid": ["plain solid color fabric", "single-color cloth with woven texture", "plain cotton fabric in one color",
              "undyed linen fabric", "plain blue denim fabric", "a bolt of plain wool cloth", "plain felt fabric",
              "smooth velvet in one color", "corduroy fabric", "fabric with no print or pattern",
              "muslin or canvas fabric", "solid colored silk"],
    "stripe": ["striped fabric", "striped textile", "striped cotton fabric", "breton stripe fabric", "awning stripe fabric",
               "vertical stripes on cloth", "striped linen", "nautical striped fabric", "pinstripe fabric",
               "fabric with parallel lines", "red and white striped fabric", "deck chair stripes"],
    "plaid": ["plaid fabric", "tartan textile", "gingham check fabric", "scottish tartan wool", "buffalo check plaid cloth",
              "houndstooth pattern fabric", "windowpane check fabric", "checked flannel", "criss-cross grid pattern fabric",
              "madras plaid cotton fabric", "checkered tablecloth fabric", "tartan pattern"],
    "dot": ["polka dot fabric", "dotted textile", "polka dot cotton fabric", "small dots printed on fabric", "swiss dot fabric",
            "fabric covered in round dots", "pin dot pattern cloth", "spotted fabric", "polka-dot material",
            "dobby dot woven fabric", "large polka dots on cloth", "white dots on colored fabric"],
    "floral": ["floral fabric", "flower printed textile", "floral print cotton fabric", "liberty print fabric with flowers",
               "small ditsy floral pattern on cloth", "botanical print fabric", "rose print fabric",
               "fabric with a repeating flower pattern", "floral printed material", "vintage floral fabric design",
               "chintz fabric with flowers", "cotton print with roses and leaves"],
    "geometric": ["geometric patterned fabric", "geometric print textile", "chevron zigzag fabric", "fabric with a triangles print",
                  "hexagon pattern on fabric", "diamond geometric pattern cloth", "scandinavian geometric fabric",
                  "fabric with repeating abstract shapes", "mid-century geometric print fabric",
                  "fabric with small repeating motifs", "abstract circles and diamonds printed on cloth",
                  "repeating geometric motif on textile"],
    "print": ["leopard print fabric", "paisley patterned textile", "batik printed fabric", "tie-dye pattern on cloth",
              "ikat woven fabric", "snake print fabric", "fabric with a novelty print", "camouflage pattern fabric",
              "damask pattern on fabric", "animal print textile", "busy multicolored printed fabric",
              "ornate paisley print"],
}
NEG_PROMPTS = {
    "person": ["a person wearing clothes", "a model wearing a dress", "someone wearing a shirt", "people in fashion clothing"],
    "mannequin": ["a mannequin in a dress", "clothes on a mannequin", "a dress form with garment", "a shop mannequin"],
    "runway": ["a fashion runway show", "fashion show catwalk", "models on a runway"],
    "illustration": ["a digital illustration or drawing", "a painted artwork", "a vector graphic design",
                     "a clip art pattern", "a sketch of a design"],
    "screenshot": ["a screenshot with text", "a website screenshot", "a page of text", "a document scan"],
    "logo": ["a logo", "a brand icon", "a sign with lettering"],
    "interior": ["a room interior", "furniture in a room", "a sofa with cushions in a living room", "home decor"],
    "food": ["a plate of food", "a meal on a table", "a dish of food"],
}
LABELS = C.CLASSES + ["neg:" + k for k in NEG_PROMPTS]

_model = None
_tok = None
_tf = None
_text_proto = None   # (15, D): 7 class text prototypes + 8 negative prototypes
_proto = None        # (29, D): 3 sub-prototypes per class + 8 negatives


def _load():
    global _model, _tok, _tf, _text_proto, _proto
    if _model is not None:
        return
    import open_clip
    m, _, tf = open_clip.create_model_and_transforms(MODEL, pretrained=PRETRAINED,
                                                     cache_dir=os.path.expanduser("~/.cache/huggingface"))
    tok = open_clip.get_tokenizer(MODEL)
    m.eval().to(DEVICE)
    _model, _tok, _tf = m, tok, tf
    with torch.no_grad():
        groups = [(c, [t.format(p) for p in CLASS_PHRASES[c] for t in TEMPLATES]) for c in C.CLASSES] + \
                 [("neg:" + k, v) for k, v in NEG_PROMPTS.items()]
        protos = []
        for _, prompts in groups:
            e = m.encode_text(tok(prompts).to(DEVICE))
            e = e / e.norm(dim=-1, keepdim=True)
            protos.append(e.mean(0))
        P = torch.stack(protos)
        _text_proto = (P / P.norm(dim=-1, keepdim=True)).cpu().numpy()
    # Text-only zero-shot ViT-B-16 agrees with the verified fabric_clean labels only ~70% (top-1) / ~86% (top-2),
    # so the 92% recall target is unreachable with text prototypes alone.  Each class therefore gets K=3
    # sub-prototypes: k-means centres of the verified fabric_clean image embeddings, mixed with the text prototype.
    P = np.vstack([_class_subprotos(), _text_proto[len(C.CLASSES):]])
    _proto = P / np.linalg.norm(P, axis=1, keepdims=True)
    print(f"[clip] {MODEL}/{PRETRAINED} on {DEVICE}; {_proto.shape[0]} prototypes "
          f"({K_SUB}x{len(C.CLASSES)} class [text alpha={ALPHA} + verified-image k-means] + {len(NEG_PROMPTS)} negatives)")


def _clean_items():
    return [(os.path.join(CLEAN, c, f), c) for c in C.CLASSES
            for f in sorted(os.listdir(os.path.join(CLEAN, c))) if f.lower().endswith((".jpg", ".jpeg", ".png"))]


def _class_subprotos():
    from sklearn.cluster import KMeans
    items = _clean_items()
    E = embed_images([p for p, _ in items], batch=64)
    labels = np.array([c for _, c in items])
    rows = []
    for ci, c in enumerate(C.CLASSES):
        Ec = E[labels == c]
        cents = KMeans(n_clusters=K_SUB, n_init=4, random_state=0).fit(Ec).cluster_centers_
        for ce in cents:
            v = ALPHA * _text_proto[ci] + (1 - ALPHA) * ce / np.linalg.norm(ce)
            rows.append(v / np.linalg.norm(v))
    return np.array(rows, dtype=np.float32)


@torch.no_grad()
def embed_images(paths, batch=64):
    """Returns (N, D) L2-normalised embeddings in path order (zero rows for undecodable)."""
    _load()
    out = np.zeros((len(paths), _model.visual.output_dim if hasattr(_model.visual, "output_dim") else 512), dtype=np.float32)
    idx, ims = [], []
    for i, p in enumerate(paths):
        try:
            ims.append(_tf(Image.open(p).convert("RGB")))
            idx.append(i)
        except Exception:
            continue
        if len(ims) == batch or i == len(paths) - 1:
            x = torch.stack(ims).to(DEVICE)
            e = _model.encode_image(x)
            e = (e / e.norm(dim=-1, keepdim=True)).float().cpu().numpy()
            for j, k in enumerate(idx):
                out[k] = e[j]
            idx, ims = [], []
    return out


@torch.no_grad()
def probs_from_embed(E):
    """(N, 15) softmax over 7 classes (sum of their K sub-prototypes) + 8 negatives."""
    _load()
    logits = E @ _proto.T * float(_model.logit_scale.exp().item())
    logits = logits - logits.max(axis=1, keepdims=True)
    ex = np.exp(logits)
    ex /= ex.sum(axis=1, keepdims=True)
    n_neg = len(NEG_PROMPTS)
    out = np.zeros((E.shape[0], len(C.CLASSES) + n_neg), dtype=np.float32)
    for ci in range(len(C.CLASSES)):
        out[:, ci] = ex[:, ci * K_SUB:(ci + 1) * K_SUB].sum(axis=1)
    out[:, len(C.CLASSES):] = ex[:, len(C.CLASSES) * K_SUB:]
    return out


def summarise(pr, target):
    """-> dict(top, top_p, target_p, rank, neg_p)"""
    order = np.argsort(-pr)
    top = LABELS[order[0]]
    ti = C.CLASSES.index(target)
    rank = int((pr > pr[ti]).sum()) + 1
    return {"top": top, "top_p": float(pr[order[0]]), "target_p": float(pr[ti]),
            "rank": rank, "neg_p": float(pr[len(C.CLASSES):].sum())}


def passes(s, T1, T2):
    """Negative prototype winning -> drop (hard veto); else target top-1 with p>=T1 or top-2 with p>=T2."""
    if s["top"].startswith("neg:"):
        return False
    return (s["rank"] == 1 and s["target_p"] >= T1) or (s["rank"] == 2 and s["target_p"] >= T2)


def clip_for_files(items):
    """items: list of (id, path). Returns {id: probs(np.array)} using an on-disk cache keyed by file md5."""
    cache = {r["key"]: np.array(r["probs"], dtype=np.float32) for r in C.load_jsonl(CACHE)}
    need, keys = [], []
    for iid, p in items:
        k = hashlib.md5(open(p, "rb").read()).hexdigest()
        keys.append(k)
        if k not in cache:
            need.append((k, p))
    print(f"[clip] {len(items)} images, {len(need)} to embed")
    if need:
        E = embed_images([p for _, p in need])
        pr = probs_from_embed(E)
        rows = [{"key": k, "probs": pr[i].round(6).tolist()} for i, (k, _) in enumerate(need)]
        C.save_jsonl(CACHE, C.load_jsonl(CACHE) + rows)
        for i, (k, _) in enumerate(need):
            cache[k] = pr[i]
    return {iid: cache[k] for (iid, _), k in zip(items, keys)}


def load_thresholds():
    return json.load(open(THRESH)) if os.path.exists(THRESH) else None


def calibrate(clean_root, out=THRESH):
    """Grid-search (T1, T2) on the verified fabric_clean images: strictest pair with recall >= 0.92."""
    items = [(f"{c}/{f}", os.path.join(clean_root, c, f)) for c in C.CLASSES
             for f in sorted(os.listdir(os.path.join(clean_root, c))) if f.lower().endswith((".jpg", ".jpeg", ".png"))]
    probs = clip_for_files(items)
    summaries = [(p.split("/")[0], summarise(probs[p], p.split("/")[0])) for p, _ in items]
    grid = []
    T1s = np.round(np.arange(0.30, 0.96, 0.05), 2)
    T2s = np.round(np.arange(0.02, 0.91, 0.02), 2)
    for T1 in T1s:
        for T2 in T2s:
            if T2 > T1:
                continue
            ok = [passes(s, T1, T2) for _, s in summaries]
            per = {c: float(np.mean([o for (cc, _), o in zip(summaries, ok) if cc == c])) for c in C.CLASSES}
            grid.append({"T1": float(T1), "T2": float(T2), "recall": float(np.mean(ok)), "per_class": per})
    ok_grid = [g for g in grid if g["recall"] >= 0.92]
    best = max(ok_grid, key=lambda g: (g["T1"] + g["T2"], g["T1"])) if ok_grid else max(grid, key=lambda g: g["recall"])
    clean_acc = float(np.mean([s["rank"] == 1 for _, s in summaries]))
    res = {"T1": best["T1"], "T2": best["T2"], "recall": best["recall"], "per_class_recall": best["per_class"],
           "clean_top1_agreement": clean_acc, "n_clean": len(items), "per_class": {}, "grid": grid,
           "K_SUB": K_SUB, "ALPHA": ALPHA, "templates": TEMPLATES, "class_phrases": CLASS_PHRASES, "neg_prompts": NEG_PROMPTS}
    json.dump(res, open(out, "w"), indent=1)
    print(f"[clip] clean top-1 agreement {clean_acc:.3f}; chosen T1={best['T1']} T2={best['T2']} recall={best['recall']:.3f}")
    for c in C.CLASSES:
        print(f"   {c:10s} recall@chosen={best['per_class'][c]:.3f}")
    return res
