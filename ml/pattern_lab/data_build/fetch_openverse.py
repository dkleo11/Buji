#!/usr/bin/env python3
"""Fetch CC-licensed fabric pattern photos from Openverse (anonymous API).

Out: data/raw/openverse/<class>/<id>.jpg  +  data/raw/meta/openverse.jsonl
Re-runnable: ids already in the meta file are skipped.
"""
import json
import os
import sys
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402

PAGES = int(os.environ.get("OV_PAGES", "4"))
QUERY_GAP = 1.0

QUERIES = {
    "solid": [
        "solid color fabric texture", "plain linen fabric texture", "linen fabric close up",
        "felt fabric texture", "wool coating fabric", "plain cotton canvas fabric",
        "chambray fabric", "muslin fabric", "velvet fabric texture", "corduroy fabric texture",
        "denim fabric texture", "plain silk fabric", "twill fabric texture", "plain fabric swatch",
        "satin fabric texture", "linen cloth texture",
    ],
    "stripe": [
        "striped fabric", "striped cotton fabric", "stripe fabric swatch", "striped textile pattern",
        "striped textile", "breton stripe fabric", "awning stripe fabric", "striped linen fabric",
        "pinstripe fabric", "nautical stripe fabric", "candy stripe fabric", "striped cloth texture",
        "vertical stripes fabric", "sailor stripe fabric", "deck chair stripe fabric", "striped fabric close up",
    ],
    "plaid": [
        "plaid fabric", "tartan fabric", "gingham fabric", "checkered fabric", "tartan wool",
        "plaid flannel fabric", "buffalo check fabric", "tartan pattern textile", "houndstooth fabric",
        "windowpane check fabric", "checked cotton fabric", "plaid cloth texture", "scottish tartan fabric",
        "check fabric swatch", "glen check fabric", "madras plaid fabric",
    ],
    "dot": [
        "polka dot fabric", "dotted fabric swatch", "polka-dot cotton fabric", "spotted fabric pattern",
        "polka dots fabric texture", "polka dot textile", "dotted cotton fabric", "spotted Swiss fabric",
        "dobby dot fabric", "pin dot fabric", "polka dot cloth", "small dots pattern fabric",
        "polka dot fabric close up", "swiss dot fabric", "dotted swiss fabric", "pinpoint dot fabric",
    ],
    "floral": [
        "floral fabric", "flower printed fabric", "floral cotton fabric swatch", "liberty print fabric",
        "floral print textile", "flower pattern fabric", "floral cotton", "flower printed cloth",
        "floral fabric swatch", "liberty fabric", "floral print cotton fabric", "botanical print fabric",
        "small floral print fabric", "rose print fabric", "flower pattern textile close up", "ditsy floral fabric",
    ],
    "geometric": [
        "geometric fabric", "geometric print fabric", "abstract patterned fabric swatch", "scandinavian print fabric",
        "geometric textile pattern", "geometric print cotton fabric", "mid century geometric fabric",
        "abstract geometric textile", "triangles fabric print", "chevron fabric", "zigzag fabric pattern",
        "hexagon fabric pattern", "diamond pattern fabric", "geometric pattern cloth close up",
        "hexagonal print fabric", "triangle print textile",
    ],
    "print": [
        "animal print fabric", "paisley fabric", "tie dye fabric", "novelty print fabric",
        "leopard print fabric", "batik fabric", "ikat fabric", "zebra print fabric", "snake print fabric",
        "paisley textile pattern", "camouflage fabric texture", "damask fabric", "batik textile pattern",
        "tie dye textile", "leopard print cloth", "toile fabric",
    ],
}


def fetch_class(cls):
    """Collect candidates for one class (sequential API calls, >=1s apart)."""
    seen_ids = set()
    cands = []
    n_calls = 0
    for q in QUERIES[cls]:
        for page in range(1, PAGES + 1):
            url = ("https://api.openverse.org/v1/images/?q=" + urllib.parse.quote(q) +
                   f"&page_size=20&page={page}&license_type=all-cc&mature=false")
            d = C.api_json(url)
            n_calls += 1
            time.sleep(QUERY_GAP)
            if not d:
                break
            if d.get("_avail", 9999) < 40:
                print(f"  !! openverse daily budget low ({d['_avail']}), stopping {cls}")
                return cands, n_calls, True
            res = d.get("results", [])
            added = 0
            for r in res:
                oid = r.get("id")
                if not oid or oid in seen_ids:
                    continue
                seen_ids.add(oid)
                w, h = r.get("width") or 0, r.get("height") or 0
                if (w and h) and min(w, h) < C.MIN_SIDE:
                    continue
                src_url = r.get("url") or ""
                if not C.url_ext_ok(src_url):
                    continue
                added += 1
                cands.append({
                    "id": C.make_id("openverse", oid),
                    "class": cls, "source": "openverse", "query": q,
                    "openverse_id": oid,
                    "url": src_url, "thumb": r.get("thumbnail"),
                    "page_url": r.get("foreign_landing_url"),
                    "title": r.get("title"),
                    "license": (r.get("license") or "").upper().replace(" ", "") or None,
                    "license_url": r.get("license_url"),
                    "creator": r.get("creator"),
                    "provider": r.get("provider"),
                    "w": w, "h": h, "status": "pending",
                })
            if page >= int(d.get("page_count") or 1) or not res:
                break
    return cands, n_calls, False


def download_one(rec):
    out_dir = os.path.join(C.RAW, "openverse", rec["class"])
    os.makedirs(out_dir, exist_ok=True)
    path = os.path.join(out_dir, rec["id"] + ".jpg")
    used = None
    raw = None
    for key in ("thumb", "url"):
        u = rec.get(key)
        if not u:
            continue
        raw = C.http_get(u)
        if raw:
            used = key
            break
    if raw is None:
        rec["status"] = "download_fail"
        return rec
    jpeg, status, (w, h) = C.encode_image(raw)
    rec["status"] = status
    rec["via"] = used
    rec["w"], rec["h"] = (w, h) if (w and h) else (rec.get("w"), rec.get("h"))
    if jpeg:
        with open(path, "wb") as f:
            f.write(jpeg)
    return rec


def main():
    os.makedirs(C.META, exist_ok=True)
    meta_path = os.path.join(C.META, "openverse.jsonl")
    cand_path = os.path.join(C.META, "openverse_candidates.json")
    existing = C.load_jsonl(meta_path)
    done = {r["id"] for r in existing}
    done_ids = {r.get("openverse_id") for r in existing}
    print(f"existing: {len(existing)}")

    if os.path.exists(cand_path) and "--refresh" not in sys.argv:
        all_cands = json.load(open(cand_path))
        print(f"candidate list cached: {len(all_cands)}")
    else:
        all_cands = []
        stop = False
        calls = 0
        for cls in C.CLASSES:
            if stop:
                break
            t0 = time.time()
            cands, n, low = fetch_class(cls)
            calls += n
            new = [c for c in cands if c["id"] not in done and c["openverse_id"] not in done_ids]
            print(f"{cls:10s} cands={len(cands):5d} new={len(new):5d} calls={n} ({time.time()-t0:.0f}s)")
            all_cands.extend(new)
            stop = low
        json.dump(all_cands, open(cand_path, "w"))
        print(f"api calls: {calls}")
    # cross-class: first-come-first-served on openverse id
    seen = set()
    uniq = []
    for c in all_cands:
        if c["openverse_id"] in seen:
            continue
        seen.add(c["openverse_id"])
        uniq.append(c)
    print(f"new unique candidates to download: {len(uniq)} (api calls: {calls})")

    results = []
    with ThreadPoolExecutor(6) as ex:
        for rec in ex.map(download_one, uniq):
            results.append(rec)
            if len(results) % 100 == 0:
                print(f"  {len(results)}/{len(uniq)} {Counter(r['status'] for r in results)}", flush=True)
            if len(results) % 300 == 0:
                C.save_jsonl(meta_path, existing + results)
    C.save_jsonl(meta_path, existing + results)
    print("results:", Counter(r["status"] for r in results))
    for cls in C.CLASSES:
        rows = [r for r in existing + results if r["class"] == cls]
        print(f"  {cls:10s} total={len(rows):5d} ok={sum(r['status']=='ok' for r in rows)}")


if __name__ == "__main__":
    main()
