#!/usr/bin/env python3
"""
把微调好的 checkpoint（train.py 产出的 best.pt）导出为 Core ML mlpackage：
  输入  image  RGB ImageType，固定尺寸（与训练一致），归一化折进 scale/bias
  输出  classLabel（中文类名）+ probabilities{类名: 概率}
并做数值一致性校验（Core ML 与 PyTorch 对同一张图的最大概率差）。

用法：
  venv/bin/python export_coreml.py --ckpt ../runs/vitb16_ft/best.pt --out ../../Buji/Resources/Models/FabricPatternNet.mlpackage
"""
import argparse
import json
import os
import sys
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from PIL import Image

sys.path.insert(0, str(Path(__file__).parent))
from train import CLASSES, CLASS_CN, Classifier, load_backbone  # noqa: E402


def build_model(ckpt, device):
    visual, size, mean, std, dim, _ = load_backbone(ckpt["backbone"], ckpt.get("input_size", 0))
    probe = None
    sd = ckpt["state_dict"]
    if "head.mu" in sd:
        probe = (np.concatenate([sd["head.fc.weight"].numpy(), sd["head.fc.bias"].numpy()[:, None]], 1),
                 sd["head.mu"].numpy(), sd["head.sd"].numpy())
    model = Classifier(visual, dim, len(CLASSES), probe)
    model.load_state_dict(sd)
    return model.to(device).eval(), size, mean, std


class Wrapped(torch.nn.Module):
    """[0,1] 图像 → softmax 概率，供 trace。
    归一化 (x-mean)/std 放在模型内部做：coremltools 的 ImageType 对 4 维输入只接受标量 scale，
    按通道的 scale 列表会在 MIL 广播时报 "Incompatible dim 3"。"""

    def __init__(self, model, mean, std):
        super().__init__()
        self.model = model
        self.register_buffer("mean", torch.tensor(mean).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor(std).view(1, 3, 1, 1))

    def forward(self, x):
        x = (x - self.mean) / self.std
        return F.softmax(self.model(x), dim=1)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ckpt", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--name", default="FabricPatternNet")
    ap.add_argument("--check-dir", default="", help="抽几张图做 Core ML vs PyTorch 一致性校验")
    args = ap.parse_args()

    ckpt = torch.load(args.ckpt, map_location="cpu", weights_only=False)
    device = torch.device("cpu")
    model, size, mean, std = build_model(ckpt, device)
    print(f"backbone={ckpt['backbone']} input={size} val={ckpt.get('val')} test={ckpt.get('test')}")

    wrapped = Wrapped(model, mean, std).eval()
    example = torch.rand(1, 3, size, size)
    traced = torch.jit.trace(wrapped, example)
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    traced.save(str(out.with_suffix(".trace.pt")))

    import coremltools as ct
    # 只做 /255，归一化已在模型内部（见 Wrapped）；bias 全 0 会被 coremltools 跳过
    image_input = ct.ImageType(name="image", shape=(1, 3, size, size), color_layout=ct.colorlayout.RGB,
                               scale=1.0 / 255.0, bias=[0.0, 0.0, 0.0])
    cfg = ct.ClassifierConfig([CLASS_CN[c] for c in CLASSES])  # 默认输出名 classLabel + classLabel_probs
    mlmodel = ct.convert(
        traced, inputs=[image_input], classifier_config=cfg,
        convert_to="mlprogram", compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS17,
    )
    # coremltools 9 的坑：fp16 转换后 classify 没把原来的概率输出从 outputs 里摘掉，
    # 会多出一个 multiArray 输出；Vision 见到多输出就不再把 featureValue 当 [类名: 概率] 字典给。
    # 这里把非 classifier 的输出从描述里删掉，只留 classLabel(string) + classLabel_probs(dictionary)。
    spec = mlmodel.get_spec()
    keep = [o for o in spec.description.output if o.type.WhichOneof("Type") in ("stringType", "dictionaryType")]
    if len(keep) != 2 or len(keep) != len(spec.description.output):
        print(f"outputs before cleanup: {[o.name for o in spec.description.output]} -> keeping {[o.name for o in keep]}")
    del spec.description.output[:]
    spec.description.output.extend(keep)
    mlmodel = ct.models.MLModel(spec, weights_dir=mlmodel.weights_dir)
    mlmodel.author = "Buji"
    mlmodel.short_description = (f"布料花纹 7 类分类器：{ckpt['backbone']}；"
                                 f"val {(ckpt.get('val') or 0)*100:.1f}% test {(ckpt.get('test') or 0)*100:.1f}%")
    mlmodel.version = "2"
    mlmodel.save(str(out))
    total = sum(p.stat().st_size for p in out.rglob("*") if p.is_file())
    print(f"saved {out} ({total/1e6:.1f} MB)")

    # 一致性校验：同一张 PIL 图分别过 PyTorch 与 Core ML
    if args.check_dir:
        import torchvision.transforms as T
        # 模型输入是固定尺寸，PIL 图先按训练同样的几何变换裁好再喂给两边（CoreML 不替我们缩放）
        geo = T.Compose([T.Resize(size, interpolation=T.InterpolationMode.BILINEAR), T.CenterCrop(size)])
        # Wrapped 内部已做 (x-mean)/std，参考路径只做 ToTensor；再 Normalize 一次就是双重归一化
        to_tensor = T.ToTensor()
        # data_smoke 的类别目录是软链，Path.rglob 不会跟进，用 os.walk(followlinks)
        files = []
        for root, _, names in os.walk(args.check_dir, followlinks=True):
            files += [Path(root) / n for n in sorted(names) if n.lower().endswith((".jpg", ".jpeg", ".png"))]
        files = sorted(files)[:12]
        max_diff, agree = 0.0, 0
        for f in files:
            img = geo(Image.open(f).convert("RGB"))
            with torch.no_grad():
                p_t = wrapped(to_tensor(img)[None])[0].numpy()
            p_c = mlmodel.predict({"image": img})
            probs = np.array([p_c["classLabel_probs"][CLASS_CN[c]] for c in CLASSES])
            max_diff = max(max_diff, float(np.abs(p_t - probs).max()))
            agree += int(p_t.argmax() == probs.argmax())
        print(f"parity on {len(files)} imgs: max |Δp| = {max_diff:.4f}, argmax agree {agree}/{len(files)}")
    json.dump({"backbone": ckpt["backbone"], "input_size": size, "val": ckpt.get("val"), "test": ckpt.get("test"),
               "size_mb": total / 1e6, "classes": [CLASS_CN[c] for c in CLASSES]},
              open(out.with_suffix(".export.json"), "w"), indent=2, ensure_ascii=False)


if __name__ == "__main__":
    main()
