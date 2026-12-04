#!/usr/bin/env python3
"""Apply the full manual review (data/review/verdicts.json, keyed by sheet index) to qc.csv.
Rejected rows: stage_fail='review', kept=0.  Writes data/review/review_labels.csv (one row per reviewed image)."""
import csv
import json
import os
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402
import qc  # noqa: E402

REVIEW_DIR = os.path.join(C.DATA, "review")


def main():
    plan = json.load(open(os.path.join(REVIEW_DIR, "plan.json")))
    verd = json.load(open(os.path.join(REVIEW_DIR, "verdicts.json")))
    idx2id = {}  # (class, idx) -> id
    for sheet, items in plan.items():
        cls, k = sheet.rsplit("_", 1)
        for idx, pid in items:
            idx2id[(cls, int(k) * 64 - 64 + int(idx))] = pid  # sheet labels continue across a class's sheets
    reject = {idx2id[(cls, int(i))]: v for cls, d in verd.items() if cls != "_note" for i, v in d.items()}
    rows = list(csv.DictReader(open(qc.QC_CSV)))
    fields = list(rows[0].keys())
    stats = Counter()
    labels = []
    reviewed = set(idx2id.values())
    rows_by_id = {r["id"]: r for r in rows}
    for pid in sorted(reviewed):
        r = rows_by_id[pid]
        if pid in reject:
            v, note = reject[pid].split("|", 1)
        else:
            v, note = "ok", ""
        labels.append((pid, r["class"], v, note))
    stats = Counter((c, v) for _, c, v, _ in labels)
    for r in rows:
        if r["stage_fail"] not in ("", "review"):
            continue
        if r["id"] in reject:
            r["stage_fail"] = "review"; r["kept"] = "0"
        elif r["id"] in reviewed:
            r["stage_fail"] = ""; r["kept"] = "1"
    for c in C.CLASSES:
        ok = stats[(c, "ok")]; nf = stats[(c, "not_fabric")]; wc = stats[(c, "wrong_class")]
        print(f"  {c:10s} keep {ok:4d}  reject not_fabric {nf:3d} wrong_class {wc:3d}  ({(nf + wc) / (ok + nf + wc) * 100:.0f}% removed)")
    print("  total keep", sum(stats[(c, 'ok')] for c in C.CLASSES))
    tmp = qc.QC_CSV + ".tmp"
    with open(tmp, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        for r in rows:
            w.writerow(r)
    os.replace(tmp, qc.QC_CSV)
    with open(os.path.join(REVIEW_DIR, "review_labels.csv"), "w", newline="") as f:
        w = csv.writer(f); w.writerow(["id", "class", "verdict", "note"]); w.writerows(labels)
    print("qc.csv updated; review_labels.csv written")


if __name__ == "__main__":
    main()
