#!/usr/bin/env python3
"""QC pipeline for the fetched candidates.  All decisions are recorded in data/qc.csv.

  step 1  decode / short side >= 300 / RGB / long edge 640 / JPEG q88   (done at fetch time; re-validated here)
  step 2  global 64-bit pHash dedup (hamming <= 6, first-come-first-served across classes)
  step 3  degenerate filter (gray std < 5 or unique colours == 1)
  step 4  CLIP relevance filter (OpenCLIP ViT-B-16, 7 classes + 8 negatives; thresholds.json)
  step 5  audit contact sheets (12% per class, >= 25) -> data/audit/<class>.jpg

Usage:
  qc.py --calibrate            calibrate T1/T2 on fabric_clean (>=92% recall, strictest) -> thresholds.json
  qc.py                        run all steps, write qc.csv + audit sheets
  qc.py --tighten solid plaid  bump per-class thresholds one notch (0.05) and re-run steps 4-5
  qc.py --no-clip              skip step 4 (only if open_clip is unavailable)
"""
import argparse
import csv
import json
import os
import random
import sys
from collections import Counter, defaultdict

import numpy as np
from PIL import Image, ImageDraw
from scipy.fft import dctn

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402
try:
    import clip_filter as CF  # noqa: E402
except Exception as _e:  # open_clip missing
    print("[clip] import failed:", _e)
    CF = None

QC_CSV = os.path.join(C.DATA, "qc.csv")
AUDIT_DIR = os.path.join(C.DATA, "audit")
CLEAN = "/Users/leo/Desktop/布迹/ml/pattern_lab/fabric_clean"
SOURCES = ["openverse", "commons", "beglarian"]
GRAY_STD_MIN = 5.0
HAMMING_MAX = 6
_LUT = np.array([bin(i).count("1") for i in range(256)], dtype=np.uint8)


def phash_bits(im):
    a = np.asarray(im.convert("L").resize((32, 32), Image.LANCZOS), dtype=np.float64)
    low = dctn(a, norm="ortho")[:8, :8]
    return (low > np.median(low)).flatten()


def pack(bits):
    return np.packbits(bits).view(np.uint64)


def popcount(x64):
    return _LUT[np.ascontiguousarray(x64).view(np.uint8).reshape(*x64.shape, 8)].sum(axis=-1, dtype=np.int32)


def degenerate_stats(im):
    g = np.asarray(im.convert("L"), dtype=np.float64)
    a = np.asarray(im, dtype=np.uint32)
    packed_rgb = (a[..., 0] << 16) | (a[..., 1] << 8) | a[..., 2]
    return float(g.std()), int(np.unique(packed_rgb).size)


def load_records():
    recs = []
    for src in SOURCES:
        for r in C.load_jsonl(os.path.join(C.META, src + ".jsonl")):
            r["_path"] = os.path.join(C.RAW, src, r["class"], r["id"] + ".jpg")
            recs.append(r)
    return recs


def run(recs, use_clip=True, write_sheets=True):
    rows = []
    kept_hashes, kept_ids, kept_cls = [], [], []
    # ---- step 1: decode / size --------------------------------------------------------
    stage1 = []
    for r in recs:
        row = {"id": r["id"], "class": r["class"], "source": r["source"], "query": r.get("query") or r.get("via") or "",
               "title": r.get("title") or "", "license": r.get("license") or "", "creator": r.get("creator") or "",
               "fetch_status": r.get("status"), "stage_fail": "", "phash": "", "dup_of": "", "dup_class": "",
               "gray_std": "", "n_colors": "", "clip_top": "", "clip_top_p": "", "clip_target_p": "", "clip_rank": "",
               "clip_pass": "", "kept": 0}
        if r.get("status") != "ok":
            row["stage_fail"] = {"download_fail": "download", "decode_fail": "decode", "too_small": "too_small"}.get(r.get("status"), r.get("status"))
            rows.append(row); continue
        if not os.path.exists(r["_path"]):
            row["stage_fail"] = "file_missing"; rows.append(row); continue
        try:
            im = Image.open(r["_path"]); im.load()
        except Exception:
            row["stage_fail"] = "decode"; rows.append(row); continue
        w0, h0 = int(r.get("w") or 0), int(r.get("h") or 0)
        if w0 and h0 and min(w0, h0) < C.MIN_SIDE:
            row["stage_fail"] = "too_small"; rows.append(row); continue
        row["_im"] = im
        rows.append(row); stage1.append(row)
    print(f"step1: {len(stage1)} / {len(rows)} decodable & >= {C.MIN_SIDE}px")
    # ---- step 2: pHash dedup ----------------------------------------------------------
    stage2 = []
    for row in stage1:
        h = pack(phash_bits(row["_im"]))
        row["phash"] = f"{int(h):016x}"
        if kept_hashes:
            d = popcount(h[None] ^ np.array(kept_hashes, dtype=np.uint64))
            j = int(np.argmin(d))
            if d[j] <= HAMMING_MAX:
                row["stage_fail"] = "dup"; row["dup_of"] = kept_ids[j]; row["dup_class"] = kept_cls[j]
                continue
        kept_hashes.append(h); kept_ids.append(row["id"]); kept_cls.append(row["class"])
        stage2.append(row)
    print(f"step2: {len(stage2)} after pHash dedup (removed {len(stage1)-len(stage2)})")
    # ---- step 3: degenerate -----------------------------------------------------------
    stage3 = []
    for row in stage2:
        gs, nc = degenerate_stats(row.pop("_im"))
        row["gray_std"], row["n_colors"] = round(gs, 2), nc
        if gs < GRAY_STD_MIN or nc == 1:
            row["stage_fail"] = "degenerate"; continue
        stage3.append(row)
    print(f"step3: {len(stage3)} after degenerate filter (removed {len(stage2)-len(stage3)})")
    # ---- step 4: CLIP -----------------------------------------------------------------
    th = CF.load_thresholds()
    if use_clip:
        probs = CF.clip_for_files([(row["id"], os.path.join(C.RAW, row["source"], row["class"], row["id"] + ".jpg")) for row in stage3])
        for row in stage3:
            s = CF.summarise(probs[row["id"]], row["class"])
            row.update(clip_top=s["top"], clip_top_p=round(s["top_p"], 4), clip_target_p=round(s["target_p"], 4), clip_rank=s["rank"])
            T1, T2 = th["T1"], th["T2"]
            if row["class"] in th.get("per_class", {}):
                T1, T2 = th["per_class"][row["class"]]
            row["clip_pass"] = int(CF.passes(s, T1, T2))
            if not row["clip_pass"]:
                row["stage_fail"] = "clip"
        kept = [row for row in stage3 if row["clip_pass"]]
        print(f"step4: {len(kept)} after CLIP filter (removed {len(stage3)-len(kept)}); T1={th['T1']} T2={th['T2']} per_class={th.get('per_class')}")
    else:
        kept = stage3
        print("step4: SKIPPED (no CLIP filter)")
    for row in kept:
        row["kept"] = 1
    # ---- step 5: audit sheets ---------------------------------------------------------
    for row in rows:
        row.pop("_im", None)
        row["audit"] = 0
    if write_sheets:
        write_audit_sheets(kept, rows)
    # ---- write qc.csv -----------------------------------------------------------------
    cols = ["id", "class", "source", "query", "title", "license", "creator", "fetch_status", "stage_fail", "phash", "dup_of", "dup_class",
            "gray_std", "n_colors", "clip_top", "clip_top_p", "clip_target_p", "clip_rank", "clip_pass", "kept", "audit"]
    with open(QC_CSV, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=cols, extrasaction="ignore")
        w.writeheader()
        for row in rows:
            w.writerow(row)
    print(f"wrote {QC_CSV} ({len(rows)} rows)")
    summary(rows)
    return rows


def write_audit_sheets(kept, all_rows):
    """Sample 12% (>=25) per class from `kept`, build contact sheets (8/row, 160px, numbered) and flag rows audited."""
    os.makedirs(AUDIT_DIR, exist_ok=True)
    for f in os.listdir(AUDIT_DIR):
        if f.endswith(".jpg"):
            os.remove(os.path.join(AUDIT_DIR, f))
    by_cls = defaultdict(list)
    for row in kept:
        by_cls[row["class"]].append(row)
    audit_plan = {}
    for cls, lst in by_cls.items():
        ids = sorted(r["id"] for r in lst)
        n = min(len(ids), max(25, int(round(0.12 * len(ids)))))
        sample = set(random.Random(0).sample(ids, n))
        paths = [(os.path.join(C.RAW, r["source"], r["class"], r["id"] + ".jpg"), r["id"]) for r in lst if r["id"] in sample]
        parts = [paths[i : i + 64] for i in range(0, len(paths), 64)]
        for k, part in enumerate(parts):
            name = f"{cls}.jpg" if len(parts) == 1 else f"{cls}_{k+1}.jpg"
            make_sheet(part, os.path.join(AUDIT_DIR, name), start=k * 64)
        audit_plan[cls] = [(i, p) for i, (_, p) in enumerate(paths)]
        print(f"audit {cls:10s} {len(sample)} / {len(ids)} -> {len(parts)} sheet(s)")
        for row in all_rows:
            if row["class"] == cls and row["id"] in sample:
                row["audit"] = 1
    json.dump(audit_plan, open(os.path.join(AUDIT_DIR, "sample_ids.json"), "w"), indent=1)
    return audit_plan


def make_sheet(items, out, cell=160, cols=8, start=0):
    rows_n = (len(items) + cols - 1) // cols
    sheet = Image.new("RGB", (cols * cell, rows_n * cell), (255, 255, 255))
    d = ImageDraw.Draw(sheet)
    for k, (p, iid) in enumerate(items):
        x, y = (k % cols) * cell, (k // cols) * cell
        try:
            im = Image.open(p).convert("RGB")
            im.thumbnail((cell, cell))
            sheet.paste(im, (x + (cell - im.width) // 2, y + (cell - im.height) // 2))
        except Exception:
            pass
        d.rectangle([x, y, x + 22, y + 12], fill=(0, 0, 0))
        d.text((x + 2, y), str(k + start), fill=(255, 255, 0))
    sheet.save(out, "JPEG", quality=85)


def summary(rows):
    c = Counter((r["source"], r["class"], r["stage_fail"] or "kept") for r in rows)
    print("\nsource/class/stage -> count")
    for k in sorted(c):
        print(f"  {k[0]:10s} {k[1]:10s} {k[2]:12s} {c[k]}")
    kept = Counter(r["class"] for r in rows if r["kept"])
    print("kept per class:", dict(kept), "total", sum(kept.values()))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--calibrate", action="store_true")
    ap.add_argument("--no-clip", action="store_true")
    ap.add_argument("--tighten", nargs="*", default=None)
    ap.add_argument("--no-sheets", action="store_true")
    a = ap.parse_args()
    if a.calibrate:
        CF.calibrate(CLEAN)
        return
    if a.tighten is not None:
        th = CF.load_thresholds()
        pc = th.get("per_class", {})
        for cls in a.tighten:
            T1, T2 = pc.get(cls, (th["T1"], th["T2"]))
            pc[cls] = [round(min(T1 + 0.05, 0.95), 2), round(min(T2 + 0.05, 0.9), 2)]
        th["per_class"] = pc
        json.dump(th, open(CF.THRESH, "w"), indent=1)
        print("per-class thresholds ->", pc)
    run(load_records(), use_clip=not a.no_clip, write_sheets=not a.no_sheets)


if __name__ == "__main__":
    main()
