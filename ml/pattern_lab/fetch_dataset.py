#!/usr/bin/env python3
"""从 Wikimedia Commons 抓布料花纹样本图，作为识别算法测试集。"""
import json, os, sys, ssl, time, urllib.parse, urllib.request, re

SSL_CTX = ssl.create_default_context(cafile="/etc/ssl/cert.pem")
ROOT = os.path.dirname(os.path.abspath(__file__))
DS = os.path.join(ROOT, "fabric_ds")
UA = "BujiPatternLab/1.0 (local research; contact: local)"

def urlopen(req):
    for attempt in range(5):
        try:
            time.sleep(1.2)
            return urllib.request.urlopen(req, timeout=30, context=SSL_CTX)
        except urllib.error.HTTPError as e:
            if e.code == 429 and attempt < 4:
                time.sleep(8 * (attempt + 1)); continue
            raise

QUERIES = {
    "solid":     ["plain linen fabric texture", "solid color cotton fabric", "plain wool fabric swatch"],
    "stripe":    ["striped fabric texture", "striped cotton cloth", "striped linen fabric"],
    "plaid":     ["tartan fabric texture", "gingham fabric", "plaid wool fabric"],
    "dot":       ["polka dot fabric", "dotted fabric swatch", "polka dots textile"],
    "floral":    ["floral fabric print", "flower pattern cotton fabric", "floral textile print"],
    "geometric": ["geometric pattern fabric", "houndstooth fabric", "chevron pattern textile"],
}
PER_CLASS = 7
THUMB = 640

def api(params):
    url = "https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urlopen(req) as r:
        return json.loads(r.read().decode())

def search(q, limit=40):
    data = api({"action": "query", "list": "search", "srsearch": q + " filetype:bitmap",
                "srnamespace": 6, "srlimit": limit, "format": "json"})
    return [h["title"] for h in data.get("query", {}).get("search", [])]

def thumb_url(title):
    data = api({"action": "query", "titles": title, "prop": "imageinfo",
                "iiprop": "url|mime", "iiurlwidth": THUMB, "format": "json"})
    for p in data["query"]["pages"].values():
        ii = p.get("imageinfo", [{}])[0]
        if ii.get("mime") in ("image/jpeg", "image/png"):
            return ii.get("thumburl")
    return None

def main():
    for cls, queries in QUERIES.items():
        out = os.path.join(DS, cls); os.makedirs(out, exist_ok=True)
        n = len([f for f in os.listdir(out) if f.endswith(".jpg")])
        if n >= PER_CLASS:
            print(f"{cls}: already {n}"); continue
        seen = set()
        for q in queries:
            for title in search(q):
                if title in seen: continue
                seen.add(title)
                if n >= PER_CLASS: break
                u = thumb_url(title)
                if not u: continue
                try:
                    req = urllib.request.Request(u, headers={"User-Agent": UA})
                    with urlopen(req) as r:
                        b = r.read()
                    with open(os.path.join(out, f"{n+1:02d}.jpg"), "wb") as f:
                        f.write(b)
                    n += 1
                    print(f"{cls}/{n:02d} <- {title[:70]}")
                except Exception as e:
                    print("  skip", title[:50], e)
            if n >= PER_CLASS: break
        print(f"== {cls}: {n} images")

if __name__ == "__main__":
    main()
