"""CLIP BPE tokenizer (pure python) + prompt ensemble for fabric patterns.
Output: tokens.json (for clip_lab text), prompts.json (id -> cls, text)
"""
import json, os, re, html, hashlib
from functools import lru_cache

ROOT = os.path.dirname(os.path.abspath(__file__))
VOCAB = os.path.join(ROOT, "tok/s1/vocab.json")
MERGES = os.path.join(ROOT, "tok/s1/merges.txt")

@lru_cache()
def bytes_to_unicode():
    bs = list(range(ord("!"), ord("~") + 1)) + list(range(ord("¡"), ord("¬") + 1)) + list(range(ord("®"), ord("ÿ") + 1))
    cs = bs[:]
    n = 0
    for b in range(2 ** 8):
        if b not in bs:
            bs.append(b); cs.append(2 ** 8 + n); n += 1
    cs = [chr(x) for x in cs]
    return dict(zip(bs, cs))

def get_pairs(word):
    pairs = set(); prev = word[0]
    for ch in word[1:]:
        pairs.add((prev, ch)); prev = ch
    return pairs

class Encoder:
    def __init__(self, vocab_path, merges_path):
        self.encoder = json.load(open(vocab_path))
        merges = open(merges_path).read().split("\n")[1:-1]
        merges = [tuple(m.split()) for m in merges]
        self.bpe_ranks = dict(zip(merges, range(len(merges))))
        self.byte_encoder = bytes_to_unicode()
        self.cache = {}
        self.pat = re.compile(r"""'s|'t|'re|'ve|'m|'ll|'d|[^\W\d_]+|\d|[^\s\w]+""", re.UNICODE)

    def bpe(self, token):
        if token in self.cache: return self.cache[token]
        word = tuple(token); pairs = get_pairs(word) if len(word) > 1 else set()
        while pairs:
            bigram = min(pairs, key=lambda p: self.bpe_ranks.get(p, float("inf")))
            if bigram not in self.bpe_ranks: break
            first, second = bigram; new_word = []; i = 0
            while i < len(word):
                try:
                    j = word.index(first, i)
                except ValueError:
                    new_word.extend(word[i:]); break
                new_word.extend(word[i:j]); i = j
                if word[i] == first and i < len(word) - 1 and word[i + 1] == second:
                    new_word.append(first + second); i += 2
                else:
                    new_word.append(word[i]); i += 1
            word = tuple(new_word)
            if len(word) == 1: break
            pairs = get_pairs(word)
        out = " ".join(word); self.cache[token] = out
        return out

    def encode(self, text):
        text = html.unescape(html.unescape(text))
        text = re.sub(r"\s+", " ", text).strip()
        ids = [49406]
        for tok in re.findall(self.pat, text):
            tok = "".join(self.byte_encoder[b] for b in tok.encode("utf-8"))
            ids.extend(self.encoder[b] for b in self.bpe(tok).split(" "))
        ids.append(49407)
        return ids[:77] + [0] * max(0, 77 - len(ids))

# ---------------- prompts ----------------
PROMPTS = {
    "solid":     ["a photo of plain solid color fabric",
                  "a close-up of plain dyed cloth with no pattern",
                  "solid color linen textile",
                  "a smooth single-color cotton fabric texture",
                  "plain undyed or dyed fabric without any print"],
    "stripe":    ["a photo of striped fabric",
                  "a close-up of striped cloth",
                  "a textile with vertical stripes pattern",
                  "a striped cotton material",
                  "striped woven fabric texture"],
    "plaid":     ["a photo of plaid fabric",
                  "a close-up of tartan checkered cloth",
                  "gingham check fabric texture",
                  "a checkered plaid woven textile pattern",
                  "tartan pattern fabric"],
    "dot":       ["a photo of polka dot fabric",
                  "a close-up of fabric with dots pattern",
                  "dotted swiss cotton textile",
                  "a cloth with round spots pattern",
                  "polka-dot print fabric"],
    "floral":    ["a photo of floral fabric",
                  "a close-up of flower printed cloth",
                  "a textile with a floral print pattern",
                  "small flowers printed on cotton fabric",
                  "floral pattern textile"],
    "geometric": ["a photo of geometric patterned fabric",
                  "a close-up of cloth with geometric shapes print",
                  "a textile with triangles and zigzag pattern",
                  "abstract geometric print fabric",
                  "chevron or diamond pattern fabric"],
    "print":     ["a photo of printed fabric with an abstract pattern",
                  "a close-up of animal print cloth",
                  "paisley pattern textile",
                  "tie-dye or marbled fabric",
                  "a fabric with a novelty print"],
}

if __name__ == "__main__":
    enc = Encoder(VOCAB, MERGES)
    # sanity: CLIP reference tokens for "a photo of a cat"
    ref = enc.encode("a photo of a cat")
    assert ref[:7] == [49406, 64, 1153, 684, 64, 1481, 49407], ref[:7]
    items, meta = [], {}
    for cls, plist in PROMPTS.items():
        for i, p in enumerate(plist):
            pid = f"{cls}#{i}"
            meta[pid] = {"cls": cls, "text": p}
            items.append({"id": pid, "tokens": enc.encode(p)})
    json.dump(items, open(os.path.join(ROOT, "tokens.json"), "w"))
    json.dump(meta, open(os.path.join(ROOT, "prompts.json"), "w"), ensure_ascii=False, indent=1)
    print(f"ok: {len(items)} prompts, sanity tokens {ref[:7]}")
