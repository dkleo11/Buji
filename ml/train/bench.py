#!/usr/bin/env python3
"""量各骨干在 MPS 上的微调速度：每个 batch 前向+反向耗时、数据加载吞吐。用法：bench.py vit-b16 [mobileclip-s2 ...]"""
import sys
import time
from pathlib import Path

import torch
sys.path.insert(0, str(Path(__file__).parent))
from train import load_backbone, build_transforms, FabricDataset, Classifier, CLASSES  # noqa: E402

device = torch.device("mps")
names = [a for a in sys.argv[1:] if not a.startswith("--")]
data_arg = [a for a in sys.argv[1:] if a.startswith("--data=")]
data_path = data_arg[0][len("--data="):] if data_arg else "../data/train"
for name in names:
    visual, size, mean, std, dim, _ = load_backbone(name)
    model = Classifier(visual, dim, len(CLASSES)).to(device)
    model.train()
    x = torch.randn(32, 3, size, size, device=device)
    y = torch.randint(0, len(CLASSES), (32,), device=device)
    crit = torch.nn.CrossEntropyLoss()
    opt = torch.optim.AdamW(model.parameters(), lr=1e-5)
    for i in range(3):  # warmup
        loss = crit(model(x), y); opt.zero_grad(); loss.backward(); opt.step()
    torch.mps.synchronize()
    t0 = time.time()
    n = 6
    for i in range(n):
        loss = crit(model(x), y); opt.zero_grad(); loss.backward(); opt.step()
    torch.mps.synchronize()
    dt = (time.time() - t0) / n
    params = sum(p.numel() for p in model.parameters()) / 1e6
    print(f"{name:14s} input={size} params={params:.0f}M  fwd+bwd {dt*1000:.0f} ms/batch32 = {dt/32*1000:.1f} ms/img  "
          f"-> 3000 img/epoch ≈ {dt/32*3000/60:.1f} min")
    del model, visual, x, y
    torch.mps.empty_cache()

# 数据加载吞吐（640px JPEG → RandomResizedCrop 224）
from torch.utils.data import DataLoader  # noqa: E402
ds = FabricDataset(Path(data_path), build_transforms("train", 224, [0.48, 0.456, 0.406], [0.229, 0.224, 0.225])) if Path(data_path).exists() else None
if ds and len(ds):
    dl = DataLoader(ds, batch_size=32, num_workers=6, shuffle=True)
    t0 = time.time(); n = 0
    for i, (xb, yb) in enumerate(dl):
        n += xb.shape[0]
        if i >= 20: break
    print(f"dataloader: {n/(time.time()-t0):.0f} img/s (6 workers)")
