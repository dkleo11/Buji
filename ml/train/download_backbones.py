#!/usr/bin/env python3
"""预先下载候选骨干权重到本机缓存（HF / ~/.cache/clip），并打印体积与 MPS 微调速度。"""
import sys
import time
from pathlib import Path

import torch
sys.path.insert(0, str(Path(__file__).parent))
from train import load_backbone, CLASSES  # noqa: E402

for name in sys.argv[1:]:
    t0 = time.time()
    try:
        visual, size, mean, std, dim, _ = load_backbone(name)
    except Exception as e:  # noqa: BLE001
        print(f"{name}: FAILED {type(e).__name__}: {str(e)[:300]}", flush=True)
        continue
    params = sum(p.numel() for p in visual.parameters()) / 1e6
    print(f"{name}: ok input={size} dim={dim} params={params:.1f}M (~{params*2:.0f}MB fp16) load {time.time()-t0:.0f}s", flush=True)
    del visual
