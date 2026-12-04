"""Reference numbers (no writes): zero-shot S0/S1/avg, calibrated in-sample + 5-fold, per-class accuracy.
Mirrors eval2.py exactly so the Swift verify tool can be compared line by line."""
import json, os, sys
import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.model_selection import StratifiedKFold, cross_val_score

ROOT = os.path.dirname(os.path.abspath(__file__))
CLASSES = ["solid", "stripe", "plaid", "dot", "floral", "geometric", "print"]

def load_jsonl(p):
    with open(p) as f:
        return [json.loads(l) for l in f if l.strip()]

def unit(x):
    x = np.asarray(x, dtype=np.float64); n = np.linalg.norm(x, axis=1, keepdims=True); n[n == 0] = 1
    return x / n

def prototypes(text_jsonl):
    meta = json.load(open(os.path.join(ROOT, "prompts.json")))
    rows = load_jsonl(text_jsonl)
    P = []
    for cls in CLASSES:
        embs = [r["emb"] for r in rows if meta[r["id"]]["cls"] == cls]
        P.append(np.mean(unit(np.array(embs)), axis=0))
    return unit(np.array(P))

def top3(S, y):
    return np.mean([yy in np.argsort(-s)[:3] for s, yy in zip(S, y)])

def per_class(name, y, pred):
    print(f"\n### {name}: top-1 {(pred == y).mean()*100:.1f}%")
    for i, c in enumerate(CLASSES):
        m = y == i
        print(f"  {c:>10s} {(pred[m] == i).mean()*100:5.1f}%  (n={m.sum()})")

S0r = load_jsonl(os.path.join(ROOT, "emb_s0_cc.jsonl"))
S1r = load_jsonl(os.path.join(ROOT, "emb_s1_cc.jsonl"))
y = np.array([CLASSES.index(r["cls"]) for r in S0r])
X0 = unit(np.array([r["emb"] for r in S0r])); X1 = unit(np.array([r["emb"] for r in S1r]))
P0 = prototypes(os.path.join(ROOT, "text_s0.jsonl")); P1 = prototypes(os.path.join(ROOT, "text_s1.jsonl"))
S0 = X0 @ P0.T * 100; S1 = X1 @ P1.T * 100
En = S0 / np.linalg.norm(S0, axis=1, keepdims=True) + S1 / np.linalg.norm(S1, axis=1, keepdims=True)
S = np.hstack([S0, S1])
print(f"S0 zero-shot top-1 {(S0.argmax(1) == y).mean()*100:.1f}%  top-3 {top3(S0, y)*100:.1f}%")
print(f"S1 zero-shot top-1 {(S1.argmax(1) == y).mean()*100:.1f}%  top-3 {top3(S1, y)*100:.1f}%")
print(f"S0+S1 avg zero-shot top-1 {(En.argmax(1) == y).mean()*100:.1f}%  top-3 {top3(En, y)*100:.1f}%")
cal = json.load(open(os.path.join(ROOT, "calibrator.json")))
coef = np.array(cal["coef"]); icpt = np.array(cal["intercept"])
logits = S @ coef.T + icpt
pred = logits.argmax(1)
print(f"calibrator.json in-sample top-1 {(pred == y).mean()*100:.1f}%  top-3 {top3(logits, y)*100:.1f}%")
per_class("calibrated in-sample", y, pred)
per_class("S0+S1 avg zero-shot", y, En.argmax(1))
lr = LogisticRegression(C=1.0, max_iter=5000).fit(S, y)
print(f"refit LR in-sample top-1 {(lr.predict(S) == y).mean()*100:.1f}%  (coef match: {np.allclose(lr.coef_, coef, atol=1e-3)})")
cv = StratifiedKFold(5, shuffle=True, random_state=0)
sc = cross_val_score(LogisticRegression(C=1.0, max_iter=5000), S, y, cv=cv)
print(f"5-fold CV calibrated: {sc.mean()*100:.1f}% ± {sc.std()*100:.1f}")
print("order check (first/last file):", S0r[0]["file"], S0r[-1]["file"])
