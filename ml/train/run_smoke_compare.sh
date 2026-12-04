#!/bin/zsh
# 冒烟集（342 张）上横向比较 4 个骨干的冻结探针 CV，并验证 ViT-B/16 / DINOv2-B 能否导出 Core ML。
# 正式训练等 ml/data 就绪后再跑；这里只为选骨干、排雷导出。
set +e
cd /Users/leo/Desktop/布迹/ml
export HF_HUB_OFFLINE=1
LOG=runs/smoke_compare.log
: > "$LOG"

for bb in vit-b16 dinov2-b mobileclip-s2 mobileclip-b; do
  echo "=== probe $bb $(date +%H:%M:%S) ===" >> "$LOG"
  ./venv/bin/python train/train.py --data data_smoke --backbone "$bb" --mode probe \
      --probe-rounds 8 --out "runs/smoke_${bb}_probe" >> "$LOG" 2>&1
  echo "exit=$?" >> "$LOG"
done

# 导出可行性：用探针初始化跑 1 个 epoch 拿到 best.pt，再转 Core ML 做数值一致性校验
mkdir -p /Users/leo/.hermes/cache/scratch/smoke_export
for bb in vit-b16 dinov2-b; do
  echo "=== ft1 $bb $(date +%H:%M:%S) ===" >> "$LOG"
  ./venv/bin/python train/train.py --data data_smoke --backbone "$bb" --mode finetune \
      --epochs 1 --init-probe "runs/smoke_${bb}_probe/probe.npz" \
      --out "runs/smoke_${bb}_ft1" >> "$LOG" 2>&1
  echo "exit=$?" >> "$LOG"
  echo "=== export $bb $(date +%H:%M:%S) ===" >> "$LOG"
  ./venv/bin/python train/export_coreml.py --ckpt "runs/smoke_${bb}_ft1/best.pt" \
      --out "/Users/leo/.hermes/cache/scratch/smoke_export/${bb}.mlpackage" \
      --check-dir data_smoke/test >> "$LOG" 2>&1
  echo "exit=$?" >> "$LOG"
done
echo "=== DONE $(date +%H:%M:%S) ===" >> "$LOG"
