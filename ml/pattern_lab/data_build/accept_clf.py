#!/usr/bin/env python3
"""Learned accept/reject filter on OpenCLIP ViT-B-16 features (fallback when the nearest-prototype CLIP rule is too noisy).

Per-class logistic regression: features = [image embedding, 15 CLIP prototype probs, one-hot(proposed class)];
label = accept (fabric close-up of the proposed class) / reject (not fabric / other class).
Training labels: fabric_clean (accept, 342) + manual audit labels (accept / reject).
5-fold CV gives the noise estimate; the final model is trained on all labels and applied to the QC pool.
"""
import csv
import json
import os
import sys
from collections import Counter

import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.model_selection import StratifiedKFold
from sklearn.preprocessing import StandardScaler

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402
import clip_filter as CF  # noqa: E402
import qc  # noqa: E402
import retune  # noqa: E402

MODEL_PATH = os.path.join(C.DATA, "qc_cache", "accept_clf.json")


def feats(E, pr, cls_idx):
    onehot = np.zeros((E.shape[0], 7), dtype=np.float32)
    onehot[np.arange(E.shape[0]), cls_idx] = 1
    return np.hstack([E, pr, onehot])


def build():
    rows = [r for r in csv.DictReader(open(qc.QC_CSV)) if r["kept"] == "1"]
    labels = {r["id"]: r for r in csv.DictReader(open(os.path.join(qc.AUDIT_DIR, "audit_labels.csv")))}
    emb = np.load(retune.EMB, allow_pickle=True).tolist()["emb"]
    ids = [r["id"] for r in rows]
    E = np.stack([emb[i] for i in ids])
    pr = retune.probs_variant(E, "text")
    X = feats(E, pr, np.array([C.CLASSES.index(r["class"]) for r in rows]))
    y = np.array([1 if labels.get(i, {}).get("verdict") == "ok" else 0 if i in labels and labels[i]["verdict"] != "unsure" else -1
                  for i in ids])
    # fabric_clean as positive examples (text prototypes)
    clean = [(c, f) for c in C.CLASSES for f in sorted(os.listdir(os.path.join(qc.CLEAN, c))) if f.lower().endswith(".jpg")]
    Ec = np.stack([emb[f"clean/{c}/{f}"] for c, f in clean])
    prc = retune.probs_variant(Ec, "text")
    Xc = feats(Ec, prc, np.array([C.CLASSES.index(c) for c, _ in clean]))
    return rows, ids, X, y, Xc


def cv(X, y, Xc, rows):
    lab = y >= 0
    Xl, yl = X[lab], y[lab]
    skf = StratifiedKFold(5, shuffle=True, random_state=0)
    pred = np.zeros(len(yl))
    for tr, te in skf.split(Xl, yl):
        # clean positives always in training
        Xtr = np.vstack([Xl[tr], Xc]); ytr = np.concatenate([yl[tr], np.ones(len(Xc))])
        sc = StandardScaler().fit(Xtr)
        m = LogisticRegression(C=0.1, max_iter=2000, class_weight="balanced").fit(sc.transform(Xtr), ytr)
        pred[te] = m.predict(sc.transform(Xl[te]))
    rows_lab = [r for r, l in zip(rows, lab) if l]
    kept = pred == 1
    noise = 1 - yl[kept].mean() if kept.any() else 1
    print(f"CV: kept {kept.sum()}/{len(yl)} labelled; noise among kept {noise:.3f}; good kept {((pred==1)&(yl==1)).sum()}/{(yl==1).sum()}")
    for c in C.CLASSES:
        m = np.array([r["class"] == c for r in rows_lab])
        k = kept & m
        print(f"   {c:10s} kept {k.sum():3d}/{m.sum():3d}  noise {(1-yl[k].mean()) if k.any() else 0:.3f}")


def fit_apply(X, y, Xc, rows, ids, thr):
    lab = y >= 0
    Xtr = np.vstack([X[lab], Xc]); ytr = np.concatenate([y[lab], np.ones(len(Xc))])
    sc = StandardScaler().fit(Xtr)
    m = LogisticRegression(C=0.1, max_iter=2000, class_weight="balanced").fit(sc.transform(Xtr), ytr)
    p = m.predict_proba(sc.transform(X))[:, 1]
    accept = p >= thr
    json.dump({"id": ids, "p": p.round(4).tolist(), "accept": accept.astype(int).tolist()},
              open(MODEL_PATH, "w"))
    print(f"applied: accept {accept.sum()}/{len(ids)} at thr={thr}")
    print("  by class:", Counter(rows[i]["class"] for i in range(len(ids)) if accept[i]))
    print("  by source:", Counter(rows[i]["source"] for i in range(len(ids)) if accept[i]))
    return accept


if __name__ == "__main__":
    rows, ids, X, y, Xc = build()
    cv(X, y, Xc, rows)
    thr = float(sys.argv[1]) if len(sys.argv) > 1 else 0.6
    fit_apply(X, y, Xc, rows, ids, thr)
