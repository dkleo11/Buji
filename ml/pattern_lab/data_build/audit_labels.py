#!/usr/bin/env python3
"""Convert manual audit verdicts (data/audit/verdicts.json) into data/audit/audit_labels.csv.

verdicts.json: {"<class>": {"<sheet index>": "verdict|note", ...}, ...}
verdict in {ok, not_fabric, wrong_class, unsure, non_fabric_object}
"""
import csv
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402

AUDIT = os.path.join(C.DATA, "audit")


def main():
    plan = json.load(open(os.path.join(AUDIT, "sample_ids.json")))
    verdicts = json.load(open(os.path.join(AUDIT, "verdicts.json")))
    rows = []
    for cls, idx_id in plan.items():
        v = verdicts.get(cls, {})
        for idx, iid in idx_id:
            s = v.get(str(idx), "ok|")
            verdict, _, note = s.partition("|")
            rows.append({"class": cls, "idx": idx, "id": iid, "verdict": verdict, "note": note})
    missing = [c for c in plan if c not in verdicts]
    with open(os.path.join(AUDIT, "audit_labels.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=["class", "idx", "id", "verdict", "note"])
        w.writeheader()
        w.writerows(rows)
    from collections import Counter
    print("classes not yet labelled:", missing)
    for cls in plan:
        c = Counter(r["verdict"] for r in rows if r["class"] == cls)
        n = sum(c.values())
        bad = c["not_fabric"] + c["wrong_class"]
        print(f"  {cls:10s} n={n:3d} ok={c['ok']:3d} not_fabric={c['not_fabric']} wrong_class={c['wrong_class']} "
              f"unsure={c['unsure']} -> noise {bad / n * 100 if n else 0:.1f}%")


if __name__ == "__main__":
    main()
