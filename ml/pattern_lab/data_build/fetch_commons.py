#!/usr/bin/env python3
"""Fetch CC-licensed fabric pattern photos from Wikimedia Commons.

Sources per class: (a) full-text search (namespace 6, bitmap, >=400px), (b) category members
(files, + one level of sub-categories, max 300 files per listed category).
Thumbnails at width 640 are downloaded; license/creator come from extmetadata.

Out: data/raw/commons/<class>/<id>.jpg + data/raw/meta/commons.jsonl
Re-runnable: listing cached in data/raw/meta/commons_index.json; titles already in meta skipped.
"""
import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402

INDEX = os.path.join(C.META, "commons_index.json")
MAX_CAT_FILES = 300
MAX_SUBCATS = 15
SEARCH_PAGES = 2

QUERIES = {
    "solid": ["linen fabric texture", "felt fabric", "velvet fabric", "corduroy fabric", "denim fabric texture",
              "plain cotton fabric", "wool fabric texture", "muslin fabric", "chambray fabric", "fabric swatch plain"],
    "stripe": ["striped fabric", "striped textile", "striped cotton fabric", "breton stripe fabric",
               "awning stripe fabric", "striped cloth texture", "striped linen"],
    "plaid": ["gingham fabric", "tartan fabric", "plaid fabric", "buffalo check fabric", "houndstooth fabric",
              "checked fabric", "tartan wool", "windowpane check fabric"],
    "dot": ["polka dot fabric", "dotted fabric", "dotted swiss fabric", "polka dots textile", "spotted fabric pattern"],
    "floral": ["floral fabric", "floral print textile", "flower pattern fabric", "liberty print fabric",
               "chintz fabric", "floral cotton fabric", "flower printed cloth"],
    "geometric": ["geometric fabric", "chevron fabric", "geometric textile pattern", "zigzag fabric pattern",
                  "hexagon fabric pattern", "geometric print cloth"],
    "print": ["leopard print fabric", "paisley fabric", "ikat fabric", "batik fabric", "tie dye fabric",
              "snake print fabric", "camouflage fabric texture", "damask fabric", "animal print fabric"],
}

CATEGORIES = {
    "solid": ["Corduroy"],
    "stripe": ["Striped textiles"],
    "plaid": ["Tartan textiles", "Gingham", "Tartan", "Houndstooth"],
    "dot": ["Polka dots"],
    "floral": ["Floral patterns", "Chintz"],
    "geometric": ["Textile patterns"],
    "print": ["Ikat", "Batik", "Tie-dye", "Leopard print", "Paisley", "Damask"],
}
CAT_CAP = {"Textile patterns": 150, "Batik": 200}  # generic / huge categories: limit noise


def search_titles(q):
    out = []
    for page in range(SEARCH_PAGES):
        d = C.commons_api({"action": "query", "list": "search", "srsearch": q + " filetype:bitmap filew:>400 fileh:>400",
                           "srnamespace": 6, "srlimit": 50, "sroffset": page * 50})
        if not d or "search" not in d.get("query", {}):
            break
        res = d["query"]["search"]
        out.extend(h["title"] for h in res)
        if "continue" not in d or len(res) < 50:
            break
    return out


def cat_files(cat, total_cap):
    """Files directly in a category (+ one level of sub-categories), capped."""
    titles = []
    d = C.commons_api({"action": "query", "list": "categorymembers", "cmtitle": "Category:" + cat,
                       "cmstype": "file", "cmlimit": "500"})
    if d and "categorymembers" in d.get("query", {}):
        titles.extend(m["title"] for m in d["query"]["categorymembers"])
    if len(titles) < total_cap:
        d = C.commons_api({"action": "query", "list": "categorymembers", "cmtitle": "Category:" + cat,
                           "cmstype": "subcat", "cmlimit": str(MAX_SUBCATS + 1)})
        if d and "categorymembers" in d.get("query", {}):
            subs = [m["title"] for m in d["query"]["categorymembers"]][:MAX_SUBCATS]
            for sc in subs:
                if len(titles) >= total_cap:
                    break
                d = C.commons_api({"action": "query", "list": "categorymembers", "cmtitle": sc,
                                   "cmstype": "file", "cmlimit": "100"})
                if d and "categorymembers" in d.get("query", {}):
                    titles.extend(m["title"] for m in d["query"]["categorymembers"][: total_cap - len(titles)])
    return titles[:total_cap]


def build_index():
    if os.path.exists(INDEX):
        print("index cached:", INDEX)
        return json.load(open(INDEX))
    idx = {}
    for cls in C.CLASSES:
        t0 = time.time()
        seen, titles, via = set(), [], {}
        for q in QUERIES[cls]:
            for t in search_titles(q):
                if t not in seen:
                    seen.add(t); titles.append(t); via[t] = "search:" + q
        for cat in CATEGORIES.get(cls, []):
            for t in cat_files(cat, CAT_CAP.get(cat, MAX_CAT_FILES)):
                if t not in seen:
                    seen.add(t); titles.append(t); via[t] = "category:" + cat
        idx[cls] = {"titles": titles, "via": via}
        print(f"{cls:10s} titles={len(titles):4d} ({time.time()-t0:.0f}s)", flush=True)
    os.makedirs(C.META, exist_ok=True)
    json.dump(idx, open(INDEX, "w"), ensure_ascii=False)
    return idx


def imageinfo(titles):
    """Batched imageinfo -> {title: {thumb, mime, license, artist, page, w, h}}"""
    out = {}
    for i in range(0, len(titles), 50):
        chunk = titles[i : i + 50]
        d = C.commons_api({"action": "query", "titles": "|".join(chunk), "prop": "imageinfo",
                           "iiprop": "url|mime|size|extmetadata", "iiurlwidth": str(C.MAX_SIDE)})
        if not d or "pages" not in d.get("query", {}):
            continue
        for p in d["query"]["pages"].values():
            ii = (p.get("imageinfo") or [{}])[0]
            if ii.get("mime") not in ("image/jpeg", "image/png"):
                continue
            em = ii.get("extmetadata") or {}
            out[p["title"]] = {
                "thumb": ii.get("thumburl") or ii.get("url"),
                "page": ii.get("descriptionurl"),
                "license": C.strip_html((em.get("LicenseShortName") or {}).get("value")) or None,
                "license_url": (em.get("LicenseUrl") or {}).get("value"),
                "artist": C.strip_html((em.get("Artist") or {}).get("value"))[:120] or None,
                "w": ii.get("width"), "h": ii.get("height"),
            }
        if i % 500 == 0:
            print(f"  imageinfo {i}/{len(titles)}", flush=True)
    return out


def download_one(rec):
    out_dir = os.path.join(C.RAW, "commons", rec["class"])
    os.makedirs(out_dir, exist_ok=True)
    raw = C.http_get(rec["url"], timeout=15, retries=1)
    if raw is None:
        rec["status"] = "download_fail"
        return rec
    jpeg, status, (w, h) = C.encode_image(raw)
    rec["status"] = status
    rec["w"], rec["h"] = w, h
    if jpeg:
        with open(os.path.join(out_dir, rec["id"] + ".jpg"), "wb") as f:
            f.write(jpeg)
    return rec


def main():
    idx = build_index()
    meta_path = os.path.join(C.META, "commons.jsonl")
    existing = [r for r in C.load_jsonl(meta_path) if r["status"] == "ok"]  # retry earlier failures
    done_titles = {r["title"] for r in existing}
    # first-come-first-served across classes
    seen = set()
    plan = []
    for cls in C.CLASSES:
        for t in idx[cls]["titles"]:
            if t in seen or t in done_titles:
                continue
            seen.add(t)
            plan.append((cls, t, idx[cls]["via"].get(t)))
    print(f"new titles: {len(plan)}")
    info_path = os.path.join(C.META, "commons_imageinfo.json")
    cached = json.load(open(info_path)) if os.path.exists(info_path) else {}
    missing = [t for _, t, _ in plan if t not in cached]
    print(f"imageinfo: {len(missing)} to fetch ({len(cached)} cached)")
    if missing:
        cached.update(imageinfo(missing))
        json.dump(cached, open(info_path, "w"), ensure_ascii=False)
    info = cached
    cands = []
    for cls, t, via in plan:
        ii = info.get(t)
        if not ii or not ii.get("thumb"):
            continue
        cands.append({
            "id": C.make_id("commons", t), "class": cls, "source": "commons", "query": via, "title": t,
            "url": ii["thumb"], "page_url": ii["page"], "license": ii["license"], "license_url": ii["license_url"],
            "creator": ii["artist"], "provider": "wikimedia_commons", "w": ii["w"], "h": ii["h"], "status": "pending",
        })
    print(f"candidates with thumb: {len(cands)}")
    # round-robin across classes so a partial run still covers every class evenly
    by_cls = {c: [r for r in cands if r["class"] == c] for c in C.CLASSES}
    cands = []
    while any(by_cls.values()):
        for c in C.CLASSES:
            if by_cls[c]:
                cands.append(by_cls[c].pop(0))
    results = []
    with ThreadPoolExecutor(6) as ex:
        for rec in ex.map(download_one, cands):
            results.append(rec)
            if len(results) % 100 == 0:
                print(f"  {len(results)}/{len(cands)} {Counter(r['status'] for r in results)}", flush=True)
            if len(results) % 300 == 0:
                C.save_jsonl(meta_path, existing + results)
    C.save_jsonl(meta_path, existing + results)
    print("results:", Counter(r["status"] for r in results))
    for cls in C.CLASSES:
        rows = [r for r in existing + results if r["class"] == cls]
        print(f"  {cls:10s} total={len(rows):5d} ok={sum(r['status']=='ok' for r in rows)}")


if __name__ == "__main__":
    main()
