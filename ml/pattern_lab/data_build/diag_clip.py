#!/usr/bin/env python3
"""Print CLIP confusion matrix / top-k agreement on fabric_clean for prompt iteration."""
import hashlib
import os
import sys
from collections import Counter

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402
import clip_filter as CF  # noqa: E402
import qc  # noqa: E402

root = qc.CLEAN
items = []
for c in C.CLASSES:
    for f in sorted(os.listdir(os.path.join(root, c))):
        if f.lower().endswith((".jpg", ".jpeg", ".png")):
            items.append((f"{c}/{f}", os.path.join(root, c, f)))
probs = CF.clip_for_files(items)
conf = Counter()
ranks = Counter()
rows = []
for name, p in items:
    c = name.split("/")[0]
    s = CF.summarise(probs[name], c)
    conf[(c, s["top"])] += 1
    ranks[(c, min(s["rank"], 4))] += 1
    rows.append((c, s))
print("true -> pred")
for (a, b), n in sorted(conf.items()):
    print(f"  {a:10s} -> {b:16s} {n}")
print("rank distribution per class (1,2,3,4+):")
for c in C.CLASSES:
    print(f"  {c:10s} {[ranks[(c, r)] for r in range(1, 5)]}")
top1 = np.mean([s["rank"] == 1 for _, s in rows])
top2 = np.mean([s["rank"] <= 2 for _, s in rows])
print(f"top1 agreement {top1:.3f}  top2 {top2:.3f}")
best = None
for T1 in np.round(np.arange(0.30, 0.96, 0.05), 2):
    for T2 in np.round(np.arange(0.05, 0.61, 0.05), 2):
        if T2 > T1:
            continue
        r = np.mean([CF.passes(s, T1, T2) for _, s in rows])
        if r >= 0.92:
            if best is None or (T1 + T2, T1) > (best[0] + best[1], best[0]):
                best = (T1, T2, r)
print("best strict (T1,T2,recall) with recall>=0.92:", best)
# where does target_p sit for rank-2 cases?
p2 = [s["target_p"] for _, s in rows if s["rank"] == 2]
print("rank-2 target_p percentiles:", np.percentile(p2, [10, 25, 50, 75, 90]).round(3) if p2 else None)
