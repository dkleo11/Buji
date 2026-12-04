#!/usr/bin/env python3
"""Full vision review sheets: every kept image (after strict_filter) in 64-cell contact sheets, data/review/<class>_<k>.jpg.
Verdicts go to data/review/verdicts.json as {"<id>": "<verdict>|<note>"} and are applied by review_apply.py."""
import csv
import json
import os
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402
import qc  # noqa: E402

REVIEW_DIR = os.path.join(C.DATA, "review")


def main():
    os.makedirs(REVIEW_DIR, exist_ok=True)
    for f in os.listdir(REVIEW_DIR):
        if f.endswith(".jpg"):
            os.remove(os.path.join(REVIEW_DIR, f))
    rows = [r for r in csv.DictReader(open(qc.QC_CSV)) if r["kept"] == "1"]
    by_cls = defaultdict(list)
    for r in rows:
        by_cls[r["class"]].append(r)
    plan = {}
    for cls in C.CLASSES:
        lst = sorted(by_cls[cls], key=lambda r: r["id"])
        paths = [(os.path.join(C.RAW, r["source"], r["class"], r["id"] + ".jpg"), r["id"]) for r in lst]
        parts = [paths[i:i + 64] for i in range(0, len(paths), 64)]
        for k, part in enumerate(parts):
            name = f"{cls}_{k + 1}"
            qc.make_sheet(part, os.path.join(REVIEW_DIR, name + ".jpg"), start=k * 64)
            plan[name] = [(i, pid) for i, (_, pid) in enumerate(part)]
        print(f"{cls:10s} {len(paths):4d} -> {len(parts)} sheet(s)")
    json.dump(plan, open(os.path.join(REVIEW_DIR, "plan.json"), "w"), indent=1)


if __name__ == "__main__":
    main()
