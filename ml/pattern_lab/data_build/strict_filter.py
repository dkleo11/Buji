#!/usr/bin/env python3
"""Stage-4b: strict CLIP re-filter (one tightening round after the audit showed 38-65% noise per class).

The audit showed the nearest-prototype rule lets through (a) non-fabric photos with a patterned subject and
(b) confidently mis-labelled fabrics.  Two signals, both zero-shot OpenCLIP ViT-B-16 text prototypes:
  * p_fabric : binary probe 'fabric close-up' vs 13 rich negative groups (person/mannequin/interior/place/object/art/text/...).
  * rank     : rank of the target class among the 7 class prototypes (text-only), plus its softmax probability.
Per-class rule (pf_min, rank_max, tp_min) is stored in thresholds.json['strict'] and chosen on the manual audit
labels as the loosest setting with <=~10% obvious noise (not_fabric + confirmed wrong class).
Rejected rows get stage_fail='clip_strict' in qc.csv; kept rows get clip_top/clip_p from the text prototypes.
"""
import csv
import json
import os
import sys
from collections import Counter

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402
import clip_filter as CF  # noqa: E402
import qc  # noqa: E402
import retune  # noqa: E402
from fabric_probe import p_fabric  # noqa: E402

PROBE_CACHE = os.path.join(C.DATA, "qc_cache", "fabric_probe.json")
DEFAULT_STRICT = {
    "solid": [0.8, 2, 0.5], "stripe": [0.9, 2, 0.3], "plaid": [0.9, 2, 0.5], "dot": [0.9, 2, 0.3],
    "floral": [0.95, 2, 0.3], "geometric": [0.9, 2, 0.3], "print": [0.9, 2, 0.5],
}


def main(apply=True):
    th = json.load(open(CF.THRESH))
    strict = {c: tuple(v) for c, v in (th.get("strict") or DEFAULT_STRICT).items()}
    th["strict"] = {c: list(v) for c, v in strict.items()}
    rows = list(csv.DictReader(open(qc.QC_CSV)))
    fields = list(rows[0].keys())
    kept_idx = [i for i, r in enumerate(rows) if r["stage_fail"] in ("", "clip_strict")]
    ids = [rows[i]["id"] for i in kept_idx]
    for col in ("p_fabric", "clip_strict_top", "clip_strict_p", "clip_strict_rank", "audit_round1"):
        if col not in fields:
            fields.append(col)
    r1 = {r["id"] for r in csv.DictReader(open(os.path.join(qc.AUDIT_DIR, "round1_audit_labels.csv")))} \
        if os.path.exists(os.path.join(qc.AUDIT_DIR, "round1_audit_labels.csv")) else set()
    for r in rows:
        r["audit_round1"] = "1" if r["id"] in r1 else "0"
    emb = np.load(retune.EMB, allow_pickle=True).tolist()["emb"]
    if os.path.exists(PROBE_CACHE):
        d = json.load(open(PROBE_CACHE))
    else:
        d = {"ids": [], "pf": []}
    pf_map = dict(zip(d["ids"], d["pf"]))
    need = [i for i in kept_idx if rows[i]["id"] not in pf_map]
    if need:
        E = np.stack([emb[rows[i]["id"]] for i in need])
        pf = p_fabric(E)
        for i, v in zip(need, pf):
            pf_map[rows[i]["id"]] = float(v)
        json.dump({"ids": list(pf_map), "pf": list(pf_map.values())}, open(PROBE_CACHE, "w"))
    E = np.stack([emb[i] for i in ids])
    pr = retune.probs_variant(E, "text")
    S = [CF.summarise(pr[k], rows[i]["class"]) for k, i in enumerate(kept_idx)]
    # embeddings for rows not in EMB (e.g. first run) are guaranteed by retune.py having been run on all kept rows
    stats = Counter()
    for k, i in enumerate(kept_idx):
        r = rows[i]; c = r["class"]
        pf_min, rank_max, tp_min = strict[c]
        pf = pf_map[r["id"]]
        r["p_fabric"] = f"{pf:.4f}"
        r["clip_strict_top"] = S[k]["top"]; r["clip_strict_p"] = f"{S[k]['target_p']:.4f}"; r["clip_strict_rank"] = str(S[k]["rank"])
        ok = (pf >= pf_min and S[k]["rank"] <= rank_max and S[k]["target_p"] >= tp_min
              and not S[k]["top"].startswith("neg:"))
        if ok:
            r["stage_fail"] = ""; r["kept"] = "1"; stats[(c, "kept")] += 1
        else:
            r["stage_fail"] = "clip_strict"; r["kept"] = "0"; stats[(c, "clip_strict")] += 1
    print("strict rule per class:", {c: strict[c] for c in C.CLASSES})
    for c in C.CLASSES:
        print(f"  {c:10s} kept {stats[(c, 'kept')]:4d}  rejected {stats[(c, 'clip_strict')]:4d}")
    print("  total kept", sum(v for (c, s), v in stats.items() if s == "kept"))
    if apply:
        tmp = qc.QC_CSV + ".tmp"
        with open(tmp, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
            w.writeheader()
            for r in rows:
                for col in ("p_fabric", "clip_strict_top", "clip_strict_p", "clip_strict_rank"):
                    r.setdefault(col, "")
                w.writerow(r)
        os.replace(tmp, qc.QC_CSV)
        json.dump(th, open(CF.THRESH, "w"), indent=1)
        print("qc.csv + thresholds.json updated")
        # round-2 audit sample from the final kept set
        kept_rows = [r for r in rows if r["kept"] == "1"]
        for r in rows:
            r["audit"] = "0"
        plan = qc.write_audit_sheets(kept_rows, rows)
        with open(qc.QC_CSV, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
            w.writeheader()
            for r in rows:
                w.writerow(r)
        json.dump(plan, open(os.path.join(qc.AUDIT_DIR, "sample_ids.json"), "w"), indent=1)


if __name__ == "__main__":
    main(apply="--dry" not in sys.argv)
