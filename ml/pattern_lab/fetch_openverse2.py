"""Second Openverse pass with refined queries for thin classes -> fabric_ds3"""
import os, sys, json, hashlib, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fetch_openverse as F
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from collections import Counter

DS3 = os.path.join(F.ROOT, "fabric_ds3")
Q = {
    "dot":       ["polka dots fabric texture", "polka dot textile", "dotted cotton fabric", "polka dot cloth", "small dots pattern fabric", "polka dot fabric close up"],
    "floral":    ["floral print textile", "flower pattern fabric", "floral cotton", "flower printed cloth", "floral fabric swatch", "liberty fabric"],
    "geometric": ["geometric textile pattern", "geometric print cotton fabric", "mid century geometric fabric", "abstract geometric textile", "triangles fabric print", "scandinavian fabric"],
    "stripe":    ["striped textile", "stripe pattern cloth", "striped linen fabric", "breton stripe fabric", "awning stripe fabric"],
    "plaid":     ["check fabric", "buffalo check fabric", "tartan wool", "plaid flannel fabric"],
    "print":     ["leopard print fabric", "batik fabric", "abstract print fabric", "ikat fabric"],
}
PAGES = {"dot": 2}
os.makedirs(DS3, exist_ok=True)
jobs = []
for cls, qs in Q.items():
    os.makedirs(os.path.join(DS3, cls), exist_ok=True)
    seen = set()
    existing = {os.path.splitext(f)[0] for f in os.listdir(os.path.join(DS3, cls))}
    for q in qs:
        for page in range(1, PAGES.get(cls, 1) + 1):
            url = ("https://api.openverse.org/v1/images/?q=" + urllib.parse.quote(q) +
                   f"&page_size=20&page={page}&license_type=all-cc&mature=false&extension=jpg")
            d = F.api(url); time.sleep(0.7)
            for r in (d or {}).get("results", []):
                u = r.get("url") or ""
                h = hashlib.md5(u.encode()).hexdigest()[:10]
                if h in seen or h in existing or not u.lower().endswith((".jpg", ".jpeg")): continue
                seen.add(h); jobs.append((cls, h, u))
print("candidates:", len(jobs))
with ThreadPoolExecutor(8) as ex:
    res = list(ex.map(lambda j: F.download(j[2], os.path.join(DS3, j[0], j[1] + ".jpg")), jobs))
print("results:", Counter(res))
for cls in Q:
    print(f"  {cls:10s} {len([f for f in os.listdir(os.path.join(DS3, cls)) if f.endswith('.jpg')])}")
