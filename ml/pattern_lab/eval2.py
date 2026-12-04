"""Compare prompt sets, single vs ensemble S0+S1, and calibrated LR; export best weights."""
import json, os, sys
import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.model_selection import StratifiedKFold, cross_val_score
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from eval import load_jsonl, unit, CLASSES, report

ROOT = os.path.dirname(os.path.abspath(__file__))

def prototypes(prompts_json, text_jsonl):
    meta = json.load(open(prompts_json)); rows = load_jsonl(text_jsonl)
    P = []
    for cls in CLASSES:
        embs = [r["emb"] for r in rows if meta[r["id"]]["cls"] == cls]
        P.append(np.mean(unit(np.array(embs)), axis=0))
    return unit(np.array(P))

def sims_for(model, ptag):
    rows = load_jsonl(os.path.join(ROOT, f"emb_{model}_cc.jsonl"))
    X = unit(np.array([r["emb"] for r in rows]))
    P = prototypes(os.path.join(ROOT, f"prompts{ptag}.json"), os.path.join(ROOT, f"text_{model}{ptag}.jsonl"))
    y = np.array([CLASSES.index(r["cls"]) for r in rows])
    return (X @ P.T) * 100, y

def top3(S, y):
    return np.mean([yy in np.argsort(-s)[:3] for s, yy in zip(S, y)])

cv = StratifiedKFold(5, shuffle=True, random_state=0)
best = None
for ptag in ("", "2"):
    try:
        S0, y = sims_for("s0", ptag); S1, _ = sims_for("s1", ptag)
    except FileNotFoundError as e:
        print("skip", ptag, e); continue
    En = (S0 / np.linalg.norm(S0, axis=1, keepdims=True)) + (S1 / np.linalg.norm(S1, axis=1, keepdims=True))
    for name, S in (("S0", S0), ("S1", S1), ("S0+S1 avg", En), ("S0+S1 concat", np.hstack([S0, S1]))):
        S7 = S[:, :7] if S.shape[1] == 7 else S.reshape(len(y), 2, 7).mean(1)
        pred = S7.argmax(1); zs = (pred == y).mean(); t3 = top3(S7, y)
        sc = cross_val_score(LogisticRegression(C=1.0, max_iter=5000), S, y, cv=cv)
        print(f"prompts{ptag or '1':2s} {name:15s} zero-shot {zs*100:5.1f}%  top-3 {t3*100:5.1f}%  | calibrated LR {sc.mean()*100:5.1f}% ± {sc.std()*100:.1f}")
        key = sc.mean()
        if best is None or key > best[0]: best = (key, ptag, name, S, y)
print("\nBEST:", best[1] or "1", best[2])
S, y = best[3], best[4]
lr = LogisticRegression(C=1.0, max_iter=5000).fit(S, y)
report("best calibrated (in-sample fit, for confusion structure)", y, lr.predict(S))
t3c = np.mean([yy in np.argsort(-s)[:3] for s, yy in zip(lr.decision_function(S), y)])
print(f"calibrated top-3 (in-sample): {t3c*100:.1f}%")
cls_names = [c["title"] if isinstance(c, dict) else c for c in CLASSES]
out = {"classes": CLASSES, "feature_order": ["s0_sims(7)", "s1_sims(7)"] if S.shape[1] == 14 else ["sims(7)"],
       "coef": lr.coef_.tolist(), "intercept": lr.intercept_.tolist(), "scale": 100.0, "prompts": best[1] or ""}
json.dump(out, open(os.path.join(ROOT, "calibrator.json"), "w"))
print("exported calibrator.json", np.array(lr.coef_).shape)
