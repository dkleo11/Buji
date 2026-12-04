"""Fetch real fabric photos per pattern class from Openverse (CC-licensed, anonymous API)."""
import json, os, ssl, time, urllib.parse, urllib.request, re, io, hashlib
from concurrent.futures import ThreadPoolExecutor
from PIL import Image

SSL_CTX = ssl.create_default_context(cafile="/etc/ssl/cert.pem")
ROOT = os.path.dirname(os.path.abspath(__file__))
DS = os.path.join(ROOT, "fabric_ds2")
UA = "BujiPatternLab/1.0 (local research)"
PER_QUERY = 20
MAX_SIDE = 640

QUERIES = {
    "solid":     ["plain solid color fabric", "solid cotton fabric bolt", "linen fabric texture", "plain wool fabric swatch",
                  "plain fabric", "felt fabric", "muslin fabric", "velvet fabric", "canvas fabric texture", "plain silk fabric"],
    "stripe":    ["striped fabric", "striped cotton fabric", "stripe fabric swatch", "striped textile pattern"],
    "plaid":     ["plaid fabric", "tartan fabric", "gingham fabric", "checkered fabric"],
    "dot":       ["polka dot fabric", "dotted fabric swatch", "polka-dot cotton fabric", "spotted fabric pattern"],
    "floral":    ["floral fabric", "flower printed fabric", "floral cotton fabric swatch", "liberty print fabric"],
    "geometric": ["geometric fabric", "geometric print fabric", "abstract patterned fabric swatch", "scandinavian print fabric"],
    "print":     ["animal print fabric", "paisley fabric", "tie dye fabric", "novelty print fabric"],
}

def api(url):
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=30, context=SSL_CTX) as r:
                return json.loads(r.read().decode())
        except urllib.error.HTTPError as e:
            if e.code == 429: time.sleep(10 * (attempt + 1)); continue
            print("  http", e.code, url[:80]); return None
        except Exception as e:
            time.sleep(2)
    return None

def download(url, path):
    try:
        req = urllib.request.Request(url, headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=40, context=SSL_CTX) as r:
            b = r.read(12_000_000)
        im = Image.open(io.BytesIO(b)).convert("RGB")
        if min(im.size) < 200: return "small"
        im.thumbnail((MAX_SIDE, MAX_SIDE))
        im.save(path, "JPEG", quality=88)
        return "ok"
    except Exception as e:
        return "err"

def main():
    os.makedirs(DS, exist_ok=True)
    jobs = []
    for cls, qs in QUERIES.items():
        seen = set()
        os.makedirs(os.path.join(DS, cls), exist_ok=True)
        existing = {os.path.splitext(f)[0] for f in os.listdir(os.path.join(DS, cls))}
        for q in qs:
            url = ("https://api.openverse.org/v1/images/?q=" + urllib.parse.quote(q) +
                   f"&page_size={PER_QUERY}&license_type=all-cc&mature=false&extension=jpg")
            d = api(url); time.sleep(0.8)
            if not d: continue
            for r in d.get("results", []):
                u = r.get("url") or ""
                h = hashlib.md5(u.encode()).hexdigest()[:10]
                if h in seen or h in existing or not u.lower().endswith((".jpg", ".jpeg")): continue
                seen.add(h)
                jobs.append((cls, h, u))
    print(f"candidates: {len(jobs)}")
    with ThreadPoolExecutor(8) as ex:
        res = list(ex.map(lambda j: download(j[2], os.path.join(DS, j[0], j[1] + ".jpg")), jobs))
    from collections import Counter
    print("results:", Counter(res))
    for cls in QUERIES:
        n = len([f for f in os.listdir(os.path.join(DS, cls)) if f.endswith(".jpg")])
        print(f"  {cls:10s} {n}")

if __name__ == "__main__":
    main()
