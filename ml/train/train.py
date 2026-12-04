#!/usr/bin/env python3
"""
布料花纹识别训练脚本（7 类：solid / stripe / plaid / dot / floral / geometric / print）

两种模式：
  probe    —— 冻结编码器，对每张图做 K 次随机增强取特征，再在特征上拟合线性 / MLP 分类头（几分钟）
  finetune —— 带分类头整体微调（骨干低学习率，头高学习率），选 val 最优的 epoch，最后在 test 上评估

数据目录结构（由 data 子代理生成）：
  ml/data/train/<class>/*.jpg
  ml/data/val/<class>/*.jpg
  ml/data/test/<class>/*.jpg

用法示例：
  venv/bin/python train.py --data ../data --backbone vit-b16 --mode probe --out ../runs/vitb16_probe
  venv/bin/python train.py --data ../data --backbone vit-b16 --mode finetune --epochs 30 --out ../runs/vitb16_ft
"""
import argparse
import json
import math
import os
import random
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from PIL import Image
from torch.utils.data import DataLoader, Dataset

CLASSES = ["solid", "stripe", "plaid", "dot", "floral", "geometric", "print"]
CLASS_CN = {"solid": "纯色", "stripe": "条纹", "plaid": "格纹", "dot": "波点",
            "floral": "碎花", "geometric": "几何", "print": "印花"}


# ----------------------------------------------------------------------------- 数据
class FabricDataset(Dataset):
    def __init__(self, root: Path, tfm):
        self.samples = []
        for ci, c in enumerate(CLASSES):
            d = root / c
            if not d.exists():
                continue
            for p in sorted(d.iterdir()):
                if p.suffix.lower() in (".jpg", ".jpeg", ".png"):
                    self.samples.append((p, ci))
        self.tfm = tfm

    def __len__(self):
        return len(self.samples)

    def __getitem__(self, i):
        p, ci = self.samples[i]
        img = Image.open(p).convert("RGB")
        return self.tfm(img), ci


def build_transforms(kind: str, size: int, mean, std):
    from torchvision import transforms as T
    norm = T.Normalize(mean, std)
    if kind == "train":
        # 布料花纹没有固定方向：允许 90° 旋转、上下翻转；裁剪模拟拍摄距离差异；轻微颜色扰动模拟光照
        return T.Compose([
            T.RandomResizedCrop(size, scale=(0.45, 1.0), ratio=(0.75, 1.33)),
            T.RandomHorizontalFlip(),
            T.RandomVerticalFlip(p=0.5),
            T.RandomApply([T.ColorJitter(0.25, 0.25, 0.15, 0.05)], p=0.6),
            T.Lambda(_rot90),
            T.RandomGrayscale(p=0.05),
            T.ToTensor(), norm,
        ])
    return T.Compose([T.Resize(size, interpolation=T.InterpolationMode.BILINEAR),
                      T.CenterCrop(size), T.ToTensor(), norm])


def _rot90(img):
    k = random.randint(0, 3)
    if k:
        img = img.rotate(90 * k)
    return img


# ----------------------------------------------------------------------------- 骨干
def load_backbone(name: str, input_size: int = 0):
    """返回 (visual_model, input_size, mean, std, proj_dim, feature_dim)。input_size>0 时把 ViT 改成该输入尺寸（位置编码双三次插值）"""
    if name.startswith("mobileclip"):
        # 权重与配置都从 HF 仓库读（仓库内自带 open_clip_config.json），本机已缓存 S1
        import open_clip
        hf = {"mobileclip-s1": "apple/MobileCLIP-S1-OpenCLIP", "mobileclip-s2": "apple/MobileCLIP-S2-OpenCLIP",
              "mobileclip-b": "apple/MobileCLIP-B-LT-OpenCLIP"}[name]
        model, _, preprocess = open_clip.create_model_and_transforms(f"hf-hub:{hf}")
        model = model.visual
        size = getattr(model, "image_size", None) or preprocess.crop_size[0]
        size = size[0] if isinstance(size, (tuple, list)) else size
        mean, std = preprocess.transforms[-1].mean, preprocess.transforms[-1].std
        return model, size, mean, std, feature_dim(model, size), 0

    if name.startswith("vit-"):
        import open_clip
        arch, tag = {"vit-b16": ("ViT-B-16", "laion2b_s34b_b88k"),
                     "vit-l14": ("ViT-L-14", "laion2b_s32b_b82k")}[name]
        model, _, preprocess = open_clip.create_model_and_transforms(arch, pretrained=tag, force_image_size=input_size or None)
        model = model.visual
        mean, std = preprocess.transforms[-1].mean, preprocess.transforms[-1].std
        return model, model.image_size[0], mean, std, feature_dim(model, model.image_size[0]), 0

    if name.startswith("dinov2"):
        import timm
        arch = {"dinov2-b": "vit_base_patch14_dinov2.lvd142m", "dinov2-s": "vit_small_patch14_dinov2.lvd142m"}[name]
        model = timm.create_model(arch, pretrained=True, num_classes=0)
        cfg = model.pretrained_cfg
        mean, std = cfg["mean"], cfg["std"]
        return model, cfg["input_size"][1], mean, std, feature_dim(model, cfg["input_size"][1]), 0

    raise ValueError(name)


@torch.no_grad()
def feature_dim(visual, size):
    """前向一张假图拿输出维度（不同骨干的属性名不统一，直接跑一次最稳）"""
    was_training = visual.training
    visual.eval()
    d = visual(torch.zeros(1, 3, size, size)).shape[-1]
    visual.train(was_training)
    return int(d)


class Head(nn.Module):
    """线性头。init 自探针时带标准化 + L2 归一化（与 fit_probe 的部署口径一致）：
    z = (f - mu) / sd；z = z / ||z||；logits = W z + b"""
    def __init__(self, dim_in, n_cls, probe=None):
        super().__init__()
        self.fc = nn.Linear(dim_in, n_cls)
        self.normalize = probe is not None
        if probe is not None:
            W, mu, sd = probe
            self.register_buffer("mu", torch.tensor(mu))
            self.register_buffer("sd", torch.tensor(sd))
            with torch.no_grad():
                self.fc.weight.copy_(torch.tensor(W[:, :-1]))
                self.fc.bias.copy_(torch.tensor(W[:, -1]))

    def forward(self, f):
        z = F.normalize((f - self.mu) / self.sd, dim=1) if self.normalize else f
        return self.fc(z)


class Classifier(nn.Module):
    def __init__(self, visual, dim, n_cls, probe=None):
        super().__init__()
        self.visual = visual
        self.head = Head(dim, n_cls, probe)

    def forward(self, x):
        return self.head(self.visual(x))


# ----------------------------------------------------------------------------- 工具
def pick_device():
    if torch.backends.mps.is_available():
        return torch.device("mps")
    return torch.device("cuda" if torch.cuda.is_available() else "cpu")


@torch.no_grad()
def extract_features(visual, loader, device, rounds=1, train_mode=False):
    """对 loader 跑 rounds 遍（训练集用随机增强，每遍得到不同视角），返回 (feats, labels)"""
    visual.eval()
    feats_all, labels_all = [], []
    for r in range(rounds):
        for x, y in loader:
            x = x.to(device, non_blocking=True)
            f = visual(x).float()
            feats_all.append(f.cpu().numpy())
            if r == 0:
                labels_all.append(y.numpy())
    return np.concatenate(feats_all), np.concatenate(labels_all)


def fit_probe(feats, labels, labels_single=None):
    """在冻结特征上拟合 L2 逻辑回归（C 由 5 折 CV 选），返回带 bias 的权重矩阵 [n_cls, dim+1]。
    feats 可能含同一张图的多个增强视角；labels_single 给出前 len(labels_single) 行对应的单轮标签，
    CV 只在这部分上做，避免同一张图同时出现在训练折和验证折造成泄漏。"""
    from sklearn.linear_model import LogisticRegression
    from sklearn.model_selection import cross_val_score
    mu, sd = feats.mean(0), feats.std(0) + 1e-6
    X = (feats - mu) / sd
    X = X / (np.linalg.norm(X, axis=1, keepdims=True) + 1e-6)
    if labels_single is None:
        Xcv, ycv = X, labels
    else:
        Xcv, ycv = X[:len(labels_single)], labels_single
    best_c, best_s = None, -1
    for C in (0.01, 0.03, 0.1, 0.3, 1.0, 3.0):
        clf = LogisticRegression(C=C, max_iter=2000, class_weight="balanced")
        s = cross_val_score(clf, Xcv, ycv, cv=5).mean()
        print(f"    C={C:<5} cv={s:.3f}")
        if s > best_s:
            best_c, best_s = C, s
    clf = LogisticRegression(C=best_c, max_iter=2000, class_weight="balanced").fit(X, labels)
    W = clf.coef_.copy()
    # 部署端只需三步：z = (f - mu) / sd；z = z / ||z||；logits = W z + b
    Wf = np.concatenate([W, clf.intercept_[:, None]], axis=1).astype(np.float32)
    return Wf, mu.astype(np.float32), sd.astype(np.float32), best_c


def eval_features(W, mu, sd, feats, labels):
    X = (feats - mu) / sd
    X = X / (np.linalg.norm(X, axis=1, keepdims=True) + 1e-6)
    logits = X @ W[:, :-1].T + W[:, -1]
    return logits, labels


@torch.no_grad()
def eval_model(model, loader, device):
    model.eval()
    logits_all, labels_all, times = [], [], []
    with torch.no_grad():  # 评估不建计算图：快一半，也省显存
        for x, y in loader:
            x = x.to(device)
            t0 = time.time()
            out = model(x).float()
            if device.type == "mps":
                torch.mps.synchronize()
            times.append((time.time() - t0) / x.shape[0])
            logits_all.append(out.cpu().numpy())
            labels_all.append(y.numpy())
    return np.concatenate(logits_all), np.concatenate(labels_all), float(np.mean(times))


def metrics(logits, labels):
    pred = logits.argmax(1)
    top3 = np.argsort(-logits, axis=1)[:, :3]
    overall = {"n": int(len(labels)), "top1": float((pred == labels).mean()),
               "top3": float(np.mean([l in t for l, t in zip(labels, top3)]))}
    per_class = {}
    for ci, c in enumerate(CLASSES):
        m = labels == ci
        if m.sum():
            per_class[c] = {"n": int(m.sum()), "top1": float((pred[m] == ci).mean())}
    cm = np.zeros((len(CLASSES), len(CLASSES)), dtype=int)
    for t, p in zip(labels, pred):
        cm[t, p] += 1
    return overall, per_class, cm.tolist()


def print_metrics(tag, overall, per_class, cm):
    print(f"  [{tag}] n={overall['n']} top1={overall['top1']*100:.1f}% top3={overall['top3']*100:.1f}%")
    print("    per-class: " + "  ".join(f"{c} {v['top1']*100:.0f}%({v['n']})" for c, v in per_class.items()))
    print("    confusion (rows=true, cols=pred " + "/".join(CLASSES) + ")")
    for i, row in enumerate(cm):
        print(f"      {CLASSES[i]:<9} {row}")


def seed_all(seed):
    random.seed(seed)
    np.random.seed(seed)
    torch.manual_seed(seed)


# ----------------------------------------------------------------------------- probe
def run_probe(args, device):
    visual, size, mean, std, dim, _ = load_backbone(args.backbone, args.input_size)
    visual = visual.to(device).eval()
    print(f"backbone={args.backbone} input={size} dim={dim}")
    data = Path(args.data)
    tf_tr = build_transforms("train", size, mean, std)
    tf_ev = build_transforms("eval", size, mean, std)
    ds_tr = FabricDataset(data / "train", tf_tr)
    ds_va = FabricDataset(data / "val", tf_ev) if (data / "val").exists() else None
    ds_te = FabricDataset(data / "test", tf_ev)
    print(f"train={len(ds_tr)} val={len(ds_va) if ds_va else 0} test={len(ds_te)}")
    kw = dict(batch_size=args.batch, num_workers=6, persistent_workers=True)
    tr_loader = DataLoader(ds_tr, shuffle=False, **kw)
    ev_kw = dict(batch_size=args.batch, num_workers=4)
    va_loader = DataLoader(ds_va, shuffle=False, **ev_kw) if ds_va else None
    te_loader = DataLoader(ds_te, shuffle=False, **ev_kw)

    t0 = time.time()
    feats, labels = extract_features(visual, tr_loader, device, rounds=args.probe_rounds)
    print(f"train features: {feats.shape} in {time.time()-t0:.0f}s")
    # 每一轮增强对应同一批标签，平铺 labels 对齐 feats；CV 只在第一轮（无增强泄漏）
    W, mu, sd, C = fit_probe(feats, np.tile(labels, args.probe_rounds), labels_single=labels)
    print(f"probe fitted C={C}")
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    np.savez(out / "probe.npz", W=W, mu=mu, sd=sd, C=C)
    results = {}
    if va_loader is not None:
        f, y = extract_features(visual, va_loader, device)
        lg, yy = eval_features(W, mu, sd, f, y)
        results["val"] = metrics(lg, yy)
        print_metrics("val", *results["val"])
    f, y = extract_features(visual, te_loader, device)
    lg, yy = eval_features(W, mu, sd, f, y)
    results["test"] = metrics(lg, yy)
    print_metrics("test", *results["test"])
    json.dump({"backbone": args.backbone, "mode": "probe", "C": C, "probe_rounds": args.probe_rounds,
               "results": {k: {"overall": v[0], "per_class": v[1], "confusion": v[2]} for k, v in results.items()}},
              open(out / "metrics.json", "w"), indent=2, ensure_ascii=False)
    return results


# ----------------------------------------------------------------------------- finetune
def run_finetune(args, device):
    visual, size, mean, std, dim, _ = load_backbone(args.backbone, args.input_size)
    probe = None
    if args.init_probe:
        p = np.load(args.init_probe)
        probe = (p["W"], p["mu"], p["sd"])
        assert probe[0].shape == (len(CLASSES), dim + 1), f"probe dim {probe[0].shape} != backbone dim {dim}"
        print(f"head init from probe {args.init_probe} (C={float(p['C'])})")
    model = Classifier(visual, dim, len(CLASSES), probe).to(device)
    print(f"backbone={args.backbone} input={size} dim={dim} params={sum(p.numel() for p in model.parameters())/1e6:.1f}M")

    data = Path(args.data)
    tf_tr = build_transforms("train", size, mean, std)
    tf_ev = build_transforms("eval", size, mean, std)
    ds_tr = FabricDataset(data / "train", tf_tr)
    ds_va = FabricDataset(data / "val", tf_ev)
    ds_te = FabricDataset(data / "test", tf_ev)
    print(f"train={len(ds_tr)} val={len(ds_va)} test={len(ds_te)}")
    counts = np.bincount([s[1] for s in ds_tr.samples], minlength=len(CLASSES))
    class_w = torch.tensor(counts.sum() / (len(CLASSES) * np.maximum(counts, 1)), dtype=torch.float32, device=device)
    print("train class counts:", dict(zip(CLASSES, counts.tolist())))

    g = torch.Generator()
    g.manual_seed(args.seed)
    kw = dict(batch_size=args.batch, num_workers=6, persistent_workers=True, pin_memory=False)
    tr_loader = DataLoader(ds_tr, shuffle=True, generator=g, drop_last=True, **kw)
    ev_kw = dict(batch_size=args.batch, num_workers=3, persistent_workers=True)
    va_loader = DataLoader(ds_va, shuffle=False, **ev_kw)
    te_loader = DataLoader(ds_te, shuffle=False, **ev_kw)

    # 分层学习率：骨干低、头高；bias / LayerNorm 不做权重衰减
    head_params = list(model.head.parameters())
    backbone_params = [p for n, p in model.visual.named_parameters() if not n.endswith(".bias") and "ln_" not in n and n.find("norm") < 0]
    backbone_nd = [p for n, p in model.visual.named_parameters() if n.endswith(".bias") or "ln_" in n or n.find("norm") >= 0]
    opt = torch.optim.AdamW([{"params": backbone_params, "lr": args.lr_backbone},
                             {"params": backbone_nd, "lr": args.lr_backbone, "weight_decay": 0.0},
                             {"params": head_params, "lr": args.lr_head}],
                            weight_decay=args.weight_decay)
    steps_per_epoch = len(tr_loader)
    total_steps = steps_per_epoch * args.epochs
    warmup = steps_per_epoch * args.warmup_epochs
    sched = torch.optim.lr_scheduler.LambdaLR(opt, lambda s: min((s + 1) / max(warmup, 1),
                                                                0.5 * (1 + math.cos(math.pi * min(s, total_steps) / total_steps))))
    crit = nn.CrossEntropyLoss(weight=class_w, label_smoothing=args.label_smoothing)

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    ckpt_base = {"backbone": args.backbone, "classes": CLASSES, "input_size": size, "mean": list(mean), "std": list(std),
                 "args": vars(args)}
    sd = model.state_dict()
    ema = {k: v.detach().clone() for k, v in sd.items()} if args.ema else None
    best = {"val": -1.0}
    stale = 0  # val 连续没提升的 epoch 数（配合 --patience 早停）
    history = []
    step = 0
    for epoch in range(args.epochs):
        model.train()
        if args.freeze_epochs and epoch < args.freeze_epochs:
            model.visual.eval()  # 冻结阶段：只训头，BN 统计不动（ViT 没有 BN，保守起见）
        t0 = time.time()
        running, seen = 0.0, 0
        for x, y in tr_loader:
            x, y = x.to(device), y.to(device)
            if args.freeze_epochs and epoch < args.freeze_epochs:
                with torch.no_grad():
                    f = model.visual(x)
                logits = model.head(f)
            else:
                logits = model(x)
            loss = crit(logits, y)
            opt.zero_grad(set_to_none=True)
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            opt.step()
            sched.step()
            if ema is not None:
                with torch.no_grad():  # 权重滑动平均：小数据上通常稳 0.5~1.5 个点，几乎不花时间
                    for k, v in sd.items():
                        if v.dtype.is_floating_point:
                            ema[k].mul_(args.ema).add_(v, alpha=1.0 - args.ema)
                        else:
                            ema[k].copy_(v)
            step += 1
            running += loss.item() * x.shape[0]
            seen += x.shape[0]
        cands = [("raw", None)]
        if ema is not None:
            cands.append(("ema", ema))
        val_top1, te_top1, which = -1.0, 0.0, "raw"
        raw_val = ema_val = 0.0
        for tag, state in cands:
            if state is not None:
                backup = {k: v.detach().clone() for k, v in sd.items()}
                model.load_state_dict(state)
            lg_va, y_va, _ = eval_model(model, va_loader, device)
            lg_te, y_te, _ = eval_model(model, te_loader, device)
            if state is not None:
                model.load_state_dict(backup)
            m, mt = metrics(lg_va, y_va), metrics(lg_te, y_te)
            if tag == "raw":
                raw_val = m[0]["top1"]
            else:
                ema_val = m[0]["top1"]
            if m[0]["top1"] > val_top1:
                val_top1, te_top1, which = m[0]["top1"], mt[0]["top1"], tag
        history.append({"epoch": epoch, "loss": running / max(seen, 1), "val_top1": val_top1, "test_top1": te_top1,
                        "which": which, "sec": time.time() - t0})
        print(f"epoch {epoch:02d} loss={history[-1]['loss']:.3f} val={raw_val*100:.1f}%"
              + (f" ema={ema_val*100:.1f}%" if ema is not None else "") + f" test={te_top1*100:.1f}% [{which}] ({history[-1]['sec']:.0f}s)", flush=True)
        if val_top1 > best["val"]:
            best = {"val": val_top1, "epoch": epoch, "test": te_top1, "ema": which == "ema"}
            src = model.state_dict() if which == "raw" else ema
            torch.save({**ckpt_base, "state_dict": {k: v.cpu() for k, v in src.items()},
                        "ema": which == "ema", "val": val_top1, "test": te_top1}, out / "best.pt")
            stale = 0
        else:
            stale += 1
            if args.patience and stale >= args.patience:
                print(f"early stop: val 连续 {stale} 个 epoch 没有提升（best epoch {best.get('epoch')}）", flush=True)
                break

    # 用 val 最优的权重在 test 上做最终评估
    ck = torch.load(out / "best.pt", map_location="cpu", weights_only=False)
    model.load_state_dict(ck["state_dict"])
    lg_te, y_te, t_img = eval_model(model, te_loader, device)
    final = metrics(lg_te, y_te)
    print_metrics("test(final best.pt)", *final)
    print(f"latency (MPS, batch {args.batch}, Mac): {t_img*1000:.1f} ms/img")
    json.dump({"backbone": args.backbone, "mode": "finetune", "input_size": size,
               "best_epoch": best["epoch"], "val_top1": best["val"], "test_top1": final[0]["top1"],
               "history": history,
               "results": {"test": {"overall": final[0], "per_class": final[1], "confusion": final[2]}},
               "args": vars(args)}, open(out / "metrics.json", "w"), indent=2, ensure_ascii=False)
    return {"test": final, "val_top1": best["val"]}


# ----------------------------------------------------------------------------- 交叉验证 / 最终训练
def _make_opt(model, args, steps_per_epoch, epochs):
    """与 run_finetune 相同的优化器口径：分层学习率 + warmup + cosine（epochs 是学习率日程的总轮数）。"""
    head_params = list(model.head.parameters())
    backbone_params = [p for n, p in model.visual.named_parameters() if not n.endswith(".bias") and "ln_" not in n and n.find("norm") < 0]
    backbone_nd = [p for n, p in model.visual.named_parameters() if n.endswith(".bias") or "ln_" in n or n.find("norm") >= 0]
    opt = torch.optim.AdamW([{"params": backbone_params, "lr": args.lr_backbone},
                             {"params": backbone_nd, "lr": args.lr_backbone, "weight_decay": 0.0},
                             {"params": head_params, "lr": args.lr_head}], weight_decay=args.weight_decay)
    total_steps = steps_per_epoch * epochs
    warmup = steps_per_epoch * args.warmup_epochs
    sched = torch.optim.lr_scheduler.LambdaLR(opt, lambda s: min((s + 1) / max(warmup, 1),
                                                                0.5 * (1 + math.cos(math.pi * min(s, total_steps) / total_steps))))
    return opt, sched


def _train_epoch(model, loader, opt, sched, crit, ema, decay, device, freeze):
    """训一个 epoch；ema 不为 None 时同步维护权重滑动平均。返回平均 loss。"""
    model.train()
    if freeze:
        model.visual.eval()  # 冻结阶段：只训头
    sd = model.state_dict()
    running, seen = 0.0, 0
    for x, y in loader:
        x, y = x.to(device), y.to(device)
        if freeze:
            with torch.no_grad():
                f = model.visual(x)
            logits = model.head(f)
        else:
            logits = model(x)
        loss = crit(logits, y)
        opt.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        opt.step()
        sched.step()
        if ema is not None:
            with torch.no_grad():
                for k, v in sd.items():
                    if v.dtype.is_floating_point:
                        ema[k].mul_(decay).add_(v, alpha=1.0 - decay)
                    else:
                        ema[k].copy_(v)
        running += loss.item() * x.shape[0]
        seen += x.shape[0]
    return running / max(seen, 1)


def _eval_state(model, state, loader, device):
    """用给定权重（如 ema）评估，评完恢复模型原权重。"""
    backup = {k: v.detach().clone() for k, v in model.state_dict().items()}
    model.load_state_dict(state)
    lg, y, _ = eval_model(model, loader, device)
    model.load_state_dict(backup)
    return lg, y


def _dataset_with(samples, tfm):
    """用现成的 (路径, 类别) 列表建数据集（FabricDataset 只认目录，这里直接塞 samples）。"""
    ds = FabricDataset(Path("__none__"), tfm)
    ds.samples = samples
    return ds


def _stratified_folds(samples, k_folds, seed):
    """按类别分层切 K 折：每类内部打乱后轮流分到各折，保证每折类别比例接近整体。"""
    rng = random.Random(seed)
    folds = [[] for _ in range(k_folds)]
    for ci in range(len(CLASSES)):
        idx = [i for i, s in enumerate(samples) if s[1] == ci]
        rng.shuffle(idx)
        for j, i in enumerate(idx):
            folds[j % k_folds].append(samples[i])
    return folds


def _class_weights(samples, device):
    counts = np.bincount([s[1] for s in samples], minlength=len(CLASSES))
    return torch.tensor(counts.sum() / (len(CLASSES) * np.maximum(counts, 1)), dtype=torch.float32, device=device), counts


def run_cv(args, device):
    """K 折交叉验证。留出集 = data/test（最接近真实拍摄的那批图），按类分层切成 K 折轮流留出；
    训练集 = data/train + data/val 全部 + data/test 的其余折。每折固定跑 --epochs 轮（不早停），逐轮记录留出集准确率。
    汇总后给出：每一轮的留出集合并准确率（raw / ema）、最好的轮数、该轮的逐类准确率与混淆矩阵。
    注意轮数是在同一批留出集上挑的，汇总值会略偏乐观；最终模型按这个轮数在全部数据上重训。"""
    _, size, mean, std, dim, _ = load_backbone(args.backbone, args.input_size)
    tf_tr = build_transforms("train", size, mean, std)
    tf_ev = build_transforms("eval", size, mean, std)
    data = Path(args.data)
    web = FabricDataset(data / "train", tf_tr).samples + FabricDataset(data / "val", tf_tr).samples
    heldout_all = FabricDataset(data / "test", tf_ev).samples
    folds = _stratified_folds(heldout_all, args.folds, args.seed)
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    n_cls = len(CLASSES)
    print(f"cv folds={args.folds} always-train(web)={len(web)} heldout={len(heldout_all)} per-fold={[len(f) for f in folds]}")
    cm_raw = np.zeros((args.epochs, n_cls, n_cls), dtype=int)
    cm_ema = np.zeros((args.epochs, n_cls, n_cls), dtype=int)
    fold_hist = []
    for k in range(args.folds):
        visual, size, mean, std, dim, _ = load_backbone(args.backbone, args.input_size)
        model = Classifier(visual, dim, n_cls, None).to(device)  # 头随机初始化：不用探针，避免留出折经探针泄漏
        held = folds[k]
        tr_samples = web + [s for j, f in enumerate(folds) if j != k for s in f]
        class_w, counts = _class_weights(tr_samples, device)
        print(f"fold {k}: train={len(tr_samples)} heldout={len(held)} class_counts={dict(zip(CLASSES, counts.tolist()))}")
        g = torch.Generator()
        g.manual_seed(args.seed + k)
        tr_loader = DataLoader(_dataset_with(tr_samples, tf_tr), batch_size=args.batch, shuffle=True, generator=g,
                               drop_last=True, num_workers=6, persistent_workers=True)
        ev_loader = DataLoader(_dataset_with(held, tf_ev), batch_size=args.batch, shuffle=False,
                               num_workers=3, persistent_workers=True)
        opt, sched = _make_opt(model, args, len(tr_loader), args.epochs)
        crit = nn.CrossEntropyLoss(weight=class_w, label_smoothing=args.label_smoothing)
        ema = {kk: v.detach().clone() for kk, v in model.state_dict().items()} if args.ema else None
        hist = []
        for epoch in range(args.epochs):
            t0 = time.time()
            loss = _train_epoch(model, tr_loader, opt, sched, crit, ema, args.ema, device,
                                bool(args.freeze_epochs) and epoch < args.freeze_epochs)
            lg, y, _ = eval_model(model, ev_loader, device)
            m = metrics(lg, y)
            cm_raw[epoch] += np.array(m[2])
            e_top1 = -1.0
            if ema is not None:
                lg_e, y_e = _eval_state(model, ema, ev_loader, device)
                me = metrics(lg_e, y_e)
                e_top1 = me[0]["top1"]
                cm_ema[epoch] += np.array(me[2])
            hist.append({"epoch": epoch, "loss": loss, "heldout_top1": m[0]["top1"], "heldout_top3": m[0]["top3"],
                         "ema_top1": e_top1, "sec": time.time() - t0})
            print(f"fold {k} epoch {epoch:02d} loss={loss:.3f} held={m[0]['top1']*100:.1f}%"
                  + (f" ema={e_top1*100:.1f}%" if ema is not None else "") + f" ({hist[-1]['sec']:.0f}s)", flush=True)
        fold_hist.append(hist)
        json.dump({"fold": k, "n_train": len(tr_samples), "n_heldout": len(held), "history": hist},
                  open(out / f"cv_fold{k}.json", "w"), indent=1)
        del tr_loader, ev_loader, opt, sched, model, visual, ema

    acc = lambda cm: cm.diagonal().sum() / cm.sum()
    pooled_raw = [float(acc(cm_raw[e])) for e in range(args.epochs)]
    pooled_ema = [float(acc(cm_ema[e])) for e in range(args.epochs)] if args.ema else [0.0] * args.epochs
    best_epoch = int(np.argmax(pooled_raw))
    which = "raw" if (not args.ema or pooled_raw[best_epoch] >= pooled_ema[best_epoch]) else "ema"
    cm_best = cm_raw[best_epoch] if which == "raw" else cm_ema[best_epoch]
    per_class = {c: float(cm_best[i, i] / max(cm_best[i].sum(), 1)) for i, c in enumerate(CLASSES)}
    per_fold_best = [float(max(h["heldout_top1"] for h in hist)) for hist in fold_hist]
    summary = {"backbone": args.backbone, "input_size": size, "folds": args.folds, "epochs": args.epochs,
               "n_web": len(web), "n_heldout": len(heldout_all),
               "pooled_top1_by_epoch": pooled_raw, "pooled_top1_by_epoch_ema": pooled_ema,
               "best_epoch": best_epoch, "which": which, "cv_top1": float(acc(cm_best)),
               "cv_top3": None, "per_class": per_class, "confusion": cm_best.tolist(),
               "per_fold_top1_at_best_epoch": [float(hist[best_epoch]["heldout_top1" if which == "raw" else "ema_top1"]) for hist in fold_hist],
               "per_fold_oracle_top1": per_fold_best, "args": vars(args)}
    print(f"cv summary: best_epoch={best_epoch} which={which} pooled_top1={summary['cv_top1']*100:.2f}% "
          f"(raw by epoch: {[round(a*100,1) for a in pooled_raw]}; ema: {[round(a*100,1) for a in pooled_ema]})")
    print(f"  per-fold @best: {[round(a*100,1) for a in summary['per_fold_top1_at_best_epoch']]}  oracle: {[round(a*100,1) for a in per_fold_best]}")
    print("  per-class: " + "  ".join(f"{c} {v*100:.0f}%({int(cm_best[i].sum())})" for i, (c, v) in enumerate(per_class.items())))
    print("  confusion (rows=true, cols=pred " + "/".join(CLASSES) + ")")
    for i, c in enumerate(CLASSES):
        print(f"    {c:>9}: " + " ".join(f"{v:3d}" for v in cm_best[i]))
    json.dump(summary, open(out / "cv_summary.json", "w"), indent=2, ensure_ascii=False)
    return summary


def run_final(args, device):
    """最终模型：训练集 = data/train + data/val + data/test 全部，学习率日程跨 --epochs 轮（与 cv 一致），
    训到第 --pick-epoch 轮停下（0 = 读 --cv-summary 的 best_epoch），权重取 raw / ema（auto = 读汇总）。
    没有留出集可评，准确率以 cv_summary 的交叉验证值为准。输出 final.pt，字段与 best.pt 一致，可直接导出。"""
    pick, which = args.pick_epoch, args.use_ema
    cv_ref = {}
    if pick <= 0 or which == "auto":
        cv_ref = json.load(open(args.cv_summary))
        pick = int(cv_ref["best_epoch"]) + 1 if pick <= 0 else pick  # best_epoch 是 0 起的下标 → 训练轮数 = 下标 + 1
        which = cv_ref["which"] if which == "auto" else which
    assert 1 <= pick <= args.epochs, f"--pick-epoch {pick} 必须在 1..--epochs {args.epochs} 之间"
    visual, size, mean, std, dim, _ = load_backbone(args.backbone, args.input_size)
    tf_tr = build_transforms("train", size, mean, std)
    data = Path(args.data)
    samples = sum((FabricDataset(data / s, tf_tr).samples for s in ("train", "val", "test")), [])
    class_w, counts = _class_weights(samples, device)
    print(f"final: train={len(samples)} epochs={args.epochs} stop_at={pick} which={which} class_counts={dict(zip(CLASSES, counts.tolist()))}")
    model = Classifier(visual, dim, len(CLASSES), None).to(device)
    g = torch.Generator()
    g.manual_seed(args.seed)
    loader = DataLoader(_dataset_with(samples, tf_tr), batch_size=args.batch, shuffle=True, generator=g,
                        drop_last=True, num_workers=6, persistent_workers=True)
    opt, sched = _make_opt(model, args, len(loader), args.epochs)
    crit = nn.CrossEntropyLoss(weight=class_w, label_smoothing=args.label_smoothing)
    ema = {kk: v.detach().clone() for kk, v in model.state_dict().items()} if args.ema else None
    for epoch in range(pick):
        t0 = time.time()
        loss = _train_epoch(model, loader, opt, sched, crit, ema, args.ema, device,
                            bool(args.freeze_epochs) and epoch < args.freeze_epochs)
        print(f"final epoch {epoch:02d}/{pick} loss={loss:.3f} ({time.time()-t0:.0f}s)", flush=True)
    src = ema if which == "ema" else model.state_dict()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    torch.save({"backbone": args.backbone, "classes": CLASSES, "input_size": size, "mean": list(mean), "std": list(std),
                "args": {**vars(args), "pick_epoch": pick, "use_ema": which}, "ema": which == "ema",
                "epochs_trained": pick, "n_train": len(samples), "cv": cv_ref,
                "state_dict": {k: v.cpu() for k, v in src.items()}}, out / "final.pt")
    print(f"saved {out / 'final.pt'} (epochs_trained={pick}, which={which}, cv_top1={cv_ref.get('cv_top1')})")


# ----------------------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--backbone", default="vit-b16",
                    choices=["mobileclip-s1", "mobileclip-s2", "mobileclip-b", "vit-b16", "vit-l14", "dinov2-b"])
    ap.add_argument("--mode", default="probe", choices=["probe", "finetune", "cv", "final"])
    ap.add_argument("--out", required=True)
    ap.add_argument("--folds", type=int, default=5, help="cv 模式：折数（留出集 = data/test，按类分层切）")
    ap.add_argument("--pick-epoch", type=int, default=0, help="final 模式：训练轮数（0 = 读 --cv-summary 的 best_epoch + 1）")
    ap.add_argument("--use-ema", default="auto", choices=["auto", "raw", "ema"], help="final 模式：最终权重取 raw 还是 ema（auto = 读汇总）")
    ap.add_argument("--cv-summary", default="runs/cv_vit-b16_224/cv_summary.json", help="final 模式：交叉验证汇总路径")
    ap.add_argument("--batch", type=int, default=32)
    ap.add_argument("--input-size", type=int, default=0, help="覆盖骨干输入边长（ViT 支持任意 16 的倍数；0 = 骨干默认）")
    ap.add_argument("--epochs", type=int, default=30)
    ap.add_argument("--freeze-epochs", type=int, default=2, help="前 N 个 epoch 冻结骨干只训头")
    ap.add_argument("--lr-backbone", type=float, default=1e-5)
    ap.add_argument("--lr-head", type=float, default=1e-3)
    ap.add_argument("--weight-decay", type=float, default=0.05)
    ap.add_argument("--label-smoothing", type=float, default=0.1)
    ap.add_argument("--warmup-epochs", type=float, default=1)
    ap.add_argument("--init-probe", default="", help="finetune 模式：用 probe.npz 初始化分类头")
    ap.add_argument("--probe-rounds", type=int, default=8, help="probe 模式：训练图增强遍数")
    ap.add_argument("--patience", type=int, default=0, help="finetune 模式：val 连续 N 个 epoch 不提升就早停，0 = 不早停")
    ap.add_argument("--ema", type=float, default=0.999, help="finetune 模式：权重滑动平均衰减，每轮 raw/ema 取 val 高者存 best.pt，0 = 关")
    ap.add_argument("--seed", type=int, default=0)
    args = ap.parse_args()
    seed_all(args.seed)
    device = pick_device()
    print(f"device={device} args={vars(args)}")
    if args.mode == "probe":
        run_probe(args, device)
    elif args.mode == "cv":
        run_cv(args, device)
    elif args.mode == "final":
        run_final(args, device)
    else:
        run_finetune(args, device)


if __name__ == "__main__":
    main()
