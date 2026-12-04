"""Evaluate zero-shot (prompt-ensemble prototypes) and linear probe on fabric_clean embeddings."""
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
    protos = {}
    for cls in CLASSES:
        embs = [r["emb"] for r in rows if meta[r["id"]]["cls"] == cls]
        protos[cls] = np.mean(unit(np.array(embs)), axis=0)
    return unit(np.array([protos[c] for c in CLASSES]))

def report(name, y, pred, probs=None):
    acc = (y == pred).mean()
    print(f"\n### {name}: top-1 {acc*100:.1f}%  (n={len(y)})")
    cm = np.zeros((len(CLASSES), len(CLASSES)), dtype=int)
    for t, p in zip(y, pred): cm[t, p] += 1
    print("            " + " ".join(f"{c[:5]:>6s}" for c in CLASSES))
    for i, c in enumerate(CLASSES):
        print(f"{c:>10s}  " + " ".join(f"{cm[i,j]:6d}" for j in range(len(CLASSES))) + f"   | acc {cm[i,i]/max(1,cm[i].sum())*100:5.1f}%")
    return acc

def main(emb_file, text_file, tag):
    rows = load_jsonl(emb_file)
    X = unit(np.array([r["emb"] for r in rows]))
    y = np.array([CLASSES.index(r["cls"]) for r in rows])
    src = np.array([0 if r["file"].startswith("ds2") else 1 for r in rows])
    P = prototypes(text_file)
    sims = X @ P.T
    pred = sims.argmax(1)
    top3 = np.argsort(-sims, axis=1)[:, :3]
    t3 = np.mean([yy in tt for yy, tt in zip(y, top3)])
    report(f"{tag} zero-shot", y, pred)
    print(f"    top-3: {t3*100:.1f}%")
    # calibrated zero-shot: learn per-class scale+bias on cosine sims (cross-validated)
    cal = LogisticRegression(C=1.0, max_iter=2000)
    cv = StratifiedKFold(5, shuffle=True, random_state=0)
    sc = cross_val_score(cal, sims, y, cv=cv)
    print(f"    calibrated zero-shot (per-class weights on 7 cosine sims, 5-fold CV): {sc.mean()*100:.1f}% ± {sc.std()*100:.1f}")
    # full linear probe on 512-d embedding
    for C in [0.3, 1.0, 3.0, 10.0]:
        lr = LogisticRegression(C=C, max_iter=3000)
        sc = cross_val_score(lr, X, y, cv=cv)
        print(f"    linear probe C={C:<4}: {sc.mean()*100:.1f}% ± {sc.std()*100:.1f}")
    # margin stats: how often top-1 softmax prob > 0.6 is correct
    z = sims * 14.29; z = z - z.max(1, keepdims=True); p = np.exp(z); p /= p.sum(1, keepdims=True)
    conf = p.max(1); correct = (pred == y)
    for th in [0.5, 0.7, 0.9]:
        m = conf >= th
        print(f"    conf>={th}: {m.mean()*100:4.1f}% of images, precision {correct[m].mean()*100 if m.any() else 0:5.1f}%")

if __name__ == "__main__":
    main(os.path.join(ROOT, "emb_s0_cc.jsonl"), os.path.join(ROOT, "text_s0.jsonl"), "S0 centerCrop")
    main(os.path.join(ROOT, "emb_s0_fit.jsonl"), os.path.join(ROOT, "text_s0.jsonl"), "S0 scaleFit")
    main(os.path.join(ROOT, "emb_s1_cc.jsonl"), os.path.join(ROOT, "text_s1.jsonl"), "S1 centerCrop")
