#!/usr/bin/env python3
"""Build the final splits from qc.csv.

  test  : fabric_clean (342 verified images) copied as-is
  train : all QC-kept candidates minus pHash duplicates (hamming<=6) of any test image
  val   : stratified 15% of the remaining train pool (seed 0)
Writes data/train, data/val, data/test, data/manifest.csv and appends `test_dup_of` to qc.csv.
"""
import csv
import json
import os
import random
import shutil
import sys
from collections import Counter, defaultdict

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402
import qc  # noqa: E402

MANIFEST = os.path.join(C.DATA, "manifest.csv")
QC_CSV = os.path.join(C.DATA, "qc.csv")
SPLITS = ("train", "val", "test")


def copy_clean():
    rows = []
    for cls in C.CLASSES:
        src_dir = os.path.join(qc.CLEAN, cls)
        dst_dir = os.path.join(C.DATA, "test", cls)
        os.makedirs(dst_dir, exist_ok=True)
        for f in sorted(os.listdir(src_dir)):
            if not f.lower().endswith((".jpg", ".jpeg", ".png")):
                continue
            shutil.copyfile(os.path.join(src_dir, f), os.path.join(dst_dir, f))
            h = int(qc.pack(qc.phash_bits(Image.open(os.path.join(src_dir, f)))))
            rows.append({"split": "test", "class": cls, "file": f"test/{cls}/{f}", "source": "fabric_clean",
                         "url": "", "license": "CC (Openverse/Commons; original record not kept)", "creator": "",
                         "phash": f"{h:016x}", "clip_top": "", "clip_p": ""})
    print(f"test: {len(rows)} images copied from fabric_clean")
    return rows


def main():
    for sp in ("train", "val"):
        d = os.path.join(C.DATA, sp)
        if os.path.exists(d):
            shutil.rmtree(d)
    with open(QC_CSV, newline="", encoding="utf-8") as f:
        qc_rows = list(csv.DictReader(f))
    meta = {}
    for src in qc.SOURCES:
        for r in C.load_jsonl(os.path.join(C.META, src + ".jsonl")):
            meta[r["id"]] = r
    test_rows = copy_clean()
    test_hashes = np.array([int(r["phash"], 16) for r in test_rows], dtype=np.uint64)
    test_ids = {r["file"]: r["class"] for r in test_rows}

    kept = [r for r in qc_rows if r["kept"] == "1"]
    # remove train candidates that duplicate a test image
    pool = []
    for r in kept:
        h = np.array([int(r["phash"], 16)], dtype=np.uint64)
        d = qc.popcount(h[None] ^ test_hashes[None]).reshape(-1)
        j = int(np.argmin(d))
        if d[j] <= qc.HAMMING_MAX:
            r["test_dup_of"] = test_rows[j]["file"]
            continue
        r["test_dup_of"] = ""
        pool.append(r)
    print(f"train pool after test-dedup: {len(pool)} (removed {len(kept)-len(pool)})")

    rng = random.Random(0)
    manifest = list(test_rows)
    by_cls = defaultdict(list)
    for r in pool:
        by_cls[r["class"]].append(r)
    n_val = Counter()
    for cls in C.CLASSES:
        ids = sorted(r["id"] for r in by_cls[cls])
        rng.shuffle(ids)
        k = max(1, int(round(0.15 * len(ids)))) if ids else 0
        val_ids = set(ids[:k])
        for r in by_cls[cls]:
            sp = "val" if r["id"] in val_ids else "train"
            m = meta.get(r["id"], {})
            dst = os.path.join(C.DATA, sp, cls)
            os.makedirs(dst, exist_ok=True)
            shutil.copyfile(os.path.join(C.RAW, r["source"], cls, r["id"] + ".jpg"), os.path.join(dst, r["id"] + ".jpg"))
            n_val[cls] += sp == "val"
            lic = r["license"] or ("CC" if r["source"] == "beglarian" else "")
            creator = r["creator"] or ("BeglarianFabrics/textile-dataset-sample" if r["source"] == "beglarian" else "")
            manifest.append({"split": sp, "class": cls, "file": f"{sp}/{cls}/{r['id']}.jpg", "source": r["source"],
                             "url": m.get("url") or m.get("page_url", ""), "license": lic, "creator": creator,
                             "phash": r["phash"], "clip_top": r["clip_top"], "clip_p": r["clip_target_p"]})
    cols = ["split", "class", "file", "source", "url", "license", "creator", "phash", "clip_top", "clip_p"]
    with open(MANIFEST, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=cols, extrasaction="ignore")
        w.writeheader()
        w.writerows(manifest)
    # qc.csv with the extra test_dup_of column
    qcols = list(qc_rows[0].keys()) if qc_rows else []
    if "test_dup_of" not in qcols:
        qcols.append("test_dup_of")
    with open(QC_CSV, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=qcols, extrasaction="ignore")
        w.writeheader()
        for r in qc_rows:
            w.writerow(r)
    print(f"manifest: {len(manifest)} rows -> {MANIFEST}")
    counts = Counter((r["split"], r["class"]) for r in manifest)
    for cls in C.CLASSES:
        print(f"  {cls:10s} train={counts[('train', cls)]:4d} val={counts[('val', cls)]:3d} test={counts[('test', cls)]:3d}")
    print("  total train", sum(v for (s, _), v in counts.items() if s == "train"),
          "val", sum(v for (s, _), v in counts.items() if s == "val"),
          "test", sum(v for (s, _), v in counts.items() if s == "test"))
    json.dump({f"{s}/{c}": counts[(s, c)] for s in SPLITS for c in C.CLASSES},
              open(os.path.join(C.DATA, "counts.json"), "w"), indent=1)


if __name__ == "__main__":
    main()
