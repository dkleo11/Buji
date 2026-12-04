#!/usr/bin/env python3
"""Re-tune the CLIP filter using the manual audit labels as a validation set.

Compares prototype variants (text-only vs text+image k-means) and threshold rules on the audited sample,
then writes thresholds.json with the configuration that reaches <=10% noise while keeping the most images.
"""
import csv
import json
import os
import sys
from collections import Counter, defaultdict

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402
import clip_filter as CF  # noqa: E402
import qc  # noqa: E402

EMB = os.path.join(C.DATA, "qc_cache", "emb.npy")


def probs_variant(E, variant):
    CF._load()
    if variant == "mixed":
        P = CF._proto
    else:  # text-only
        P = CF._text_proto
    logits = E @ P.T * float(CF._model.logit_scale.exp().item())
    logits -= logits.max(axis=1, keepdims=True)
    ex = np.exp(logits)
    ex /= ex.sum(axis=1, keepdims=True)
    K = CF.K_SUB if variant == "mixed" else 1
    out = np.zeros((E.shape[0], 15), dtype=np.float32)
    for ci in range(7):
        out[:, ci] = ex[:, ci * K:(ci + 1) * K].sum(1)
    out[:, 7:] = ex[:, 7 * K:]
    return out


def rule(s, T1, T2, negmax):
    if s["top"].startswith("neg:") or s["neg_p"] > negmax:
        return False
    return (s["rank"] == 1 and s["target_p"] >= T1) or (s["rank"] == 2 and s["target_p"] >= T2)


def main():
    rows = [r for r in csv.DictReader(open(qc.QC_CSV)) if r["kept"] == "1"]
    labels = {}
    for r in csv.DictReader(open(os.path.join(qc.AUDIT_DIR, "audit_labels.csv"))):
        if r["verdict"] != "unsure":
            labels[r["id"]] = r["verdict"] == "ok"
    items = [(r["id"], os.path.join(C.RAW, r["source"], r["class"], r["id"] + ".jpg")) for r in rows]
    clean = [(f"clean/{c}/{f}", os.path.join(qc.CLEAN, c, f)) for c in C.CLASSES
             for f in sorted(os.listdir(os.path.join(qc.CLEAN, c))) if f.lower().endswith(".jpg")]
    if os.path.exists(EMB):
        d = np.load(EMB, allow_pickle=True).tolist()
        emb = d["emb"]
    else:
        emb = {}
    need = [(i, p) for i, p in items + clean if i not in emb]
    if need:
        E = CF.embed_images([p for _, p in need])
        for (i, _), e in zip(need, E):
            emb[i] = e
        np.save(EMB, np.array({"emb": emb}, dtype=object), allow_pickle=True)
    ids = [i for i, _ in items]
    E = np.stack([emb[i] for i in ids])
    Eclean = np.stack([emb[i] for i, _ in clean])
    clean_cls = np.array([i.split("/")[1] for i, _ in clean])
    print(f"kept={len(ids)} labelled={len(labels)} clean={len(clean)}")

    results = []
    for variant in ("text", "mixed"):
        pr = probs_variant(E, variant)
        S = [CF.summarise(pr[i], rows[i]["class"]) for i in range(len(ids))]
        prc = probs_variant(Eclean, variant)
        Sc = [CF.summarise(prc[i], clean_cls[i]) for i in range(len(clean))]
        is_lab = np.array([i in labels for i in ids])
        y = np.array([labels.get(i, False) for i in ids])
        for T1 in np.round(np.arange(0.3, 1.0, 0.05), 2):
            for T2 in (0.0, 0.05, 0.1, 0.2, 0.3, 0.4, 0.5):
                if T2 > T1:
                    continue
                for negmax in (1.0, 0.5, 0.3, 0.2, 0.1):
                    keep = np.array([rule(s, T1, T2, negmax) for s in S])
                    k_lab = keep & is_lab
                    n_bad = int((k_lab & ~y).sum()); n_good = int((k_lab & y).sum())
                    noise = n_bad / max(n_bad + n_good, 1)
                    recall = np.mean([rule(s, T1, T2, negmax) for s in Sc])
                    results.append(dict(variant=variant, T1=float(T1), T2=float(T2), negmax=negmax, kept=int(keep.sum()),
                                        noise=noise, n_bad=n_bad, n_good=n_good, good_kept=n_good / max(y[is_lab].sum(), 1),
                                        clean_recall=float(recall)))
    # choose: noise <= 0.10 maximizing kept; else min noise
    ok = [r for r in results if r["noise"] <= 0.10 and r["n_bad"] + r["n_good"] >= 100]
    best = max(ok, key=lambda r: r["kept"]) if ok else min(results, key=lambda r: (r["noise"], -r["kept"]))
    print("BEST:", json.dumps(best))
    print("top configs by kept with noise<=0.15:")
    for r in sorted([r for r in results if r["noise"] <= 0.15], key=lambda r: -r["kept"])[:12]:
        print("  ", json.dumps(r))
    th = json.load(open(CF.THRESH))
    th.update({"T1": best["T1"], "T2": best["T2"], "NEG_MAX": best["negmax"], "PROTO": best["variant"],
               "retune": {k: v for k, v in best.items() if k != "clean_recall"}, "clean_recall_retune": best["clean_recall"],
               "per_class": {}})
    json.dump(th, open(CF.THRESH, "w"), indent=1)
    print("thresholds.json updated:", {k: th[k] for k in ("T1", "T2", "NEG_MAX", "PROTO", "clean_recall_retune")})


if __name__ == "__main__":
    main()
