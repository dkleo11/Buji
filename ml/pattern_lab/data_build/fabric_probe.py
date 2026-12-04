#!/usr/bin/env python3
"""Binary zero-shot 'fabric close-up vs anything else' probe with a much richer negative set than the 8 used in clip_filter,
evaluated on the manual audit labels.  Combined with the 7-way text rank (target class must be top-2)."""
import csv
import json
import os
import sys
from collections import Counter

import numpy as np
import torch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402
import clip_filter as CF  # noqa: E402
import qc  # noqa: E402
import retune  # noqa: E402

FABRIC = ["a close-up photo of fabric", "a textile surface filling the whole frame", "a flat piece of cloth",
          "a folded piece of fabric", "a fabric swatch", "a bolt of cloth", "a roll of textile",
          "cloth material texture", "woven textile close-up", "patterned fabric"]
NOT = {
    "person": ["a photo of a person", "a photo of a woman", "a photo of a man", "a photo of a child", "people",
               "a crowd of people", "a portrait photo", "someone wearing clothes", "a woman wearing a dress",
               "a fashion model", "a band performing", "musicians on stage"],
    "mannequin": ["a mannequin wearing clothes", "a dress form", "a garment on a hanger", "clothes hanging on a rack"],
    "interior": ["a room interior", "a bedroom", "a living room with furniture", "a sofa", "a kitchen", "a shop interior",
                 "a museum display", "a dressing room"],
    "place": ["a building", "a street", "a church", "a landscape", "the sky", "a tree", "a garden", "a city",
              "a stone wall", "a brick wall", "a cobblestone street", "a gravestone", "a monument"],
    "object": ["a handbag", "a bag", "a plate", "a bowl", "a box", "a toy", "a car", "a chair", "a sculpture",
               "a machine", "a book", "a banknote", "a coin", "a basket", "a tool", "a piece of jewelry"],
    "art": ["a drawing", "an illustration", "a painting", "a sketch", "clip art", "a poster", "a digital artwork",
            "an embroidery in a frame", "paper craft"],
    "text": ["a page of text", "a newspaper", "a document", "a screenshot of a website", "a sign with lettering",
             "a chart"],
    "food": ["a plate of food", "cookies", "a meal"],
    "nature": ["an animal", "water droplets", "a flower", "leaves", "a rock", "the sea"],
}
CACHE = os.path.join(C.DATA, "qc_cache", "fabric_probe.json")


@torch.no_grad()
def encode(prompts):
    CF._load()
    e = CF._model.encode_text(CF._tok(prompts).to(CF.DEVICE))
    e = e / e.norm(dim=-1, keepdim=True)
    e = e.mean(0)
    return (e / e.norm()).cpu().numpy()


def p_fabric(E):
    pf = encode(FABRIC)
    negs = np.stack([encode(v) for v in NOT.values()])
    P = np.vstack([pf, negs])
    logit = E @ P.T * float(CF._model.logit_scale.exp().item())
    logit -= logit.max(1, keepdims=True)
    ex = np.exp(logit); ex /= ex.sum(1, keepdims=True)
    return ex[:, 0]


def main():
    rows = [r for r in csv.DictReader(open(qc.QC_CSV)) if r["kept"] == "1"]
    labels = {r["id"]: r for r in csv.DictReader(open(os.path.join(qc.AUDIT_DIR, "audit_labels.csv")))}
    emb = np.load(retune.EMB, allow_pickle=True).tolist()["emb"]
    ids = [r["id"] for r in rows]
    E = np.stack([emb[i] for i in ids])
    clean = [(c, f) for c in C.CLASSES for f in sorted(os.listdir(os.path.join(qc.CLEAN, c))) if f.lower().endswith(".jpg")]
    Ec = np.stack([emb[f"clean/{c}/{f}"] for c, f in clean])
    if os.path.exists(CACHE):
        d = json.load(open(CACHE))
    else:
        d = {"ids": ids, "pf": p_fabric(E).tolist(), "pfc": p_fabric(Ec).tolist()}
        json.dump(d, open(CACHE, "w"))
    pf = np.array(d["pf"]); pfc = np.array(d["pfc"])
    pr = retune.probs_variant(E, "text")
    S = [CF.summarise(pr[i], rows[i]["class"]) for i in range(len(ids))]
    prc = retune.probs_variant(Ec, "text")
    Sc = [CF.summarise(prc[i], c) for i, (c, _) in enumerate(clean)]
    is_lab = np.array([i in labels and labels[i]["verdict"] != "unsure" for i in ids])
    y = np.array([labels.get(i, {}).get("verdict") == "ok" for i in ids])
    is_nf = np.array([labels.get(i, {}).get("verdict") == "not_fabric" for i in ids])
    print("p_fabric on clean: mean", pfc.mean().round(3), "median", np.median(pfc).round(3))
    print("p_fabric on audit ok:", np.median(pf[is_lab & y]).round(3), " not_fabric:", np.median(pf[is_lab & is_nf]).round(3),
          " wrong_class:", np.median(pf[is_lab & ~y & ~is_nf]).round(3))
    print(f"{'pf>=':6s}{'rank<=':7s}{'kept':>6s}{'noise':>7s}{'nf':>5s}{'wc':>5s}{'good%':>7s}{'cleanR':>8s}")
    best = None
    for t in (0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 0.95):
        for rk in (2, 1):
            keep = np.array([(pf[i] >= t and S[i]["rank"] <= rk and not S[i]["top"].startswith("neg:")) for i in range(len(ids))])
            kc = np.mean([(pfc[i] >= t and Sc[i]["rank"] <= rk and not Sc[i]["top"].startswith("neg:")) for i in range(len(clean))])
            k = keep & is_lab
            noise = 1 - y[k].mean() if k.any() else 1
            nf = int((k & is_nf).sum()); wc = int((k & ~y & ~is_nf).sum())
            good = (k & y).sum() / (is_lab & y).sum()
            print(f"{t:<6.2f}{rk:<7d}{keep.sum():>6d}{noise:>7.3f}{nf:>5d}{wc:>5d}{good:>7.2f}{kc:>8.3f}")
            if noise <= 0.10 and (best is None or keep.sum() > best[0]):
                best = (int(keep.sum()), t, rk, noise, good, kc)
    print("BEST", best)
    if best:
        t, rk = best[1], best[2]
        keep = np.array([(pf[i] >= t and S[i]["rank"] <= rk and not S[i]["top"].startswith("neg:")) for i in range(len(ids))])
        print("  by class:", Counter(rows[i]["class"] for i in range(len(ids)) if keep[i]))
        print("  by source:", Counter(rows[i]["source"] for i in range(len(ids)) if keep[i]))
        json.dump({"ids": ids, "pf": pf.round(4).tolist(), "keep": keep.astype(int).tolist(), "thr": t, "rank_max": rk},
                  open(os.path.join(C.DATA, "qc_cache", "fabric_probe_keep.json"), "w"))


if __name__ == "__main__":
    main()
