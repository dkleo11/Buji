import json, ssl, urllib.parse, urllib.request, time, sys
SSL_CTX = ssl.create_default_context(cafile="/etc/ssl/cert.pem")
UA = "BujiPatternLab/1.0 (local research)"
API = "https://commons.wikimedia.org/w/api.php"

def api(params):
    params = dict(params, format="json"); url = API + "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    for attempt in range(4):
        try:
            time.sleep(0.6)
            with urllib.request.urlopen(req, timeout=30, context=SSL_CTX) as r:
                return json.loads(r.read().decode())
        except urllib.error.HTTPError as e:
            if e.code == 429: time.sleep(8); continue
            raise

for prefix in sys.argv[1:]:
    d = api({"action": "query", "list": "allcategories", "acprefix": prefix, "aclimit": 30})
    cats = [c["*"] for c in d["query"]["allcategories"]]
    print(f"== {prefix}: {cats}")
