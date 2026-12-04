"""Prompt-set variants -> tokens2.json / prompts2.json"""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_tokens import Encoder, VOCAB, MERGES, ROOT

KW = {
    "solid": ["plain", "solid color", "plain dyed"],
    "stripe": ["striped", "stripe", "pinstripe"],
    "plaid": ["plaid", "tartan", "gingham", "checkered"],
    "dot": ["polka dot", "dotted", "spotted"],
    "floral": ["floral", "flower print", "flowered"],
    "geometric": ["geometric", "abstract geometric", "chevron", "zigzag"],
    "print": ["animal print", "paisley", "tie-dye", "abstract print", "novelty print"],
}
TEMPLATES = ["a close-up photo of {} fabric", "a photo of {} fabric texture", "a flat lay of {} fabric"]

PROMPTS = {}
for cls, kws in KW.items():
    lst = []
    for k in kws:
        for t in TEMPLATES: lst.append(t.format(k))
    PROMPTS[cls] = lst

if __name__ == "__main__":
    enc = Encoder(VOCAB, MERGES)
    items, meta = [], {}
    for cls, plist in PROMPTS.items():
        for i, p in enumerate(plist):
            pid = f"{cls}#{i}"; meta[pid] = {"cls": cls, "text": p}
            items.append({"id": pid, "tokens": enc.encode(p)})
    json.dump(items, open(os.path.join(ROOT, "tokens2.json"), "w"))
    json.dump(meta, open(os.path.join(ROOT, "prompts2.json"), "w"), ensure_ascii=False, indent=1)
    print(f"ok: {len(items)} prompts (variant 2)")
