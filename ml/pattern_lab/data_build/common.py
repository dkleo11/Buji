"""Shared helpers for the Buji fabric-pattern data build (Openverse / Commons / HF).

All network access goes through here: polite UA, SSL ctx, 429 back-off, >=1s API spacing.
"""
import hashlib
import io
import json
import os
import re
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request

from PIL import Image

Image.MAX_IMAGE_PIXELS = 80_000_000  # reject decompression bombs

SSL_CTX = ssl.create_default_context(cafile="/etc/ssl/cert.pem")
UA = "BujiPatternLab/1.0 (local research; fabric dataset build)"
DATA = "/Users/leo/Desktop/布迹/ml/data"
RAW = os.path.join(DATA, "raw")
META = os.path.join(RAW, "meta")
CLASSES = ["solid", "stripe", "plaid", "dot", "floral", "geometric", "print"]
MAX_SIDE = 640
MIN_SIDE = 300
API_GAP = 1.05
_last_api = [0.0]


def _gap():
    """Enforce >= API_GAP seconds between API calls (process-wide)."""
    dt = time.time() - _last_api[0]
    if dt < API_GAP:
        time.sleep(API_GAP - dt)
    _last_api[0] = time.time()


def http_get(url, timeout=30, max_bytes=15_000_000, retries=2):
    """GET with UA + 429/5xx back-off and a hard per-request deadline. Returns bytes or None."""
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            t0 = time.time()
            with urllib.request.urlopen(req, timeout=timeout, context=SSL_CTX) as r:
                chunks, total = [], 0
                while True:
                    chunk = r.read(65536)
                    if not chunk:
                        break
                    chunks.append(chunk)
                    total += len(chunk)
                    if total >= max_bytes or time.time() - t0 > timeout:
                        break
                return b"".join(chunks)
        except urllib.error.HTTPError as e:
            if e.code == 429:
                time.sleep(10 * (attempt + 1))
                continue
            if 500 <= e.code < 600 and attempt < retries - 1:
                time.sleep(3 * (attempt + 1))
                continue
            return None
        except Exception:
            time.sleep(2 * (attempt + 1))
    return None


def api_json(url):
    """Openverse: rate-limited GET returning JSON (dict) or None."""
    for attempt in range(5):
        _gap()
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=30, context=SSL_CTX) as r:
                avail = int(r.headers.get("x-ratelimit-available-anon_sustained", "9999") or 9999)
                d = json.loads(r.read().decode())
                d["_avail"] = avail
                return d
        except urllib.error.HTTPError as e:
            if e.code == 429:
                time.sleep(15 * (attempt + 1))
                continue
            print("  openverse http", e.code, url[:90])
            return None
        except Exception:
            time.sleep(3)
    return None


def commons_api(params):
    """Wikimedia Commons API: JSON dict (with rate-limit gap) or None."""
    params = dict(params, format="json")
    url = "https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode(params)
    for attempt in range(5):
        _gap()
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=30, context=SSL_CTX) as r:
                return json.loads(r.read().decode())
        except urllib.error.HTTPError as e:
            if e.code == 429:
                time.sleep(15 * (attempt + 1))
                continue
            print("  commons http", e.code)
            return None
        except Exception:
            time.sleep(3)
    return None


def encode_image(raw_bytes):
    """QC step 1: decode, short side >= MIN_SIDE, RGB, long edge 640, JPEG q=88.
    Returns (jpeg_bytes | None, status, (w, h) original)."""
    try:
        im = Image.open(io.BytesIO(raw_bytes))
        im.load()
    except Exception:
        return None, "decode_fail", (0, 0)
    w, h = im.size
    if min(w, h) < MIN_SIDE:
        return None, "too_small", (w, h)
    im = im.convert("RGB")
    im.thumbnail((MAX_SIDE, MAX_SIDE), Image.LANCZOS)
    buf = io.BytesIO()
    im.save(buf, "JPEG", quality=88, optimize=True)
    return buf.getvalue(), "ok", (w, h)


def url_ext_ok(u):
    ext = os.path.splitext(urllib.parse.urlparse(u or "").path)[1].lower()
    return ext in (".jpg", ".jpeg", ".png")


def make_id(*parts):
    return hashlib.md5("|".join(str(p) for p in parts).encode()).hexdigest()[:12]


def strip_html(s):
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", "", s or "")).strip()


def load_jsonl(path):
    if not os.path.exists(path):
        return []
    out = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line:
                out.append(json.loads(line))
    return out


def save_jsonl(path, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    os.replace(tmp, path)
