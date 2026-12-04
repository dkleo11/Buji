#!/bin/zsh
# 正式训练一条龙：等数据交付 → probe（224/336 并行）→ 微调（224/336 并行，EMA + 早停）→ 按 val 选模型 → 导出 CoreML + 校验 → 装进 App
# 用法：cd ml && train/run_full_train.sh            （日志 runs/full_train.log，各阶段日志 runs/full_*/log.txt）
set -u
cd "$(dirname "$0")/.."
export HF_HUB_OFFLINE=1 PYTHONUNBUFFERED=1
PY=./venv/bin/python
LOG=runs/full_train.log
OUT_APP=../Buji/Resources/Models/FabricPatternNet.mlpackage
EPOCHS=${EPOCHS:-40}
log() { echo "$(date +%H:%M:%S) $*" | tee -a "$LOG"; }
count() { find -L "$1" -name '*.jpg' 2>/dev/null | wc -l | tr -d ' '; }
val_of() { $PY -c "import json,sys; print(json.load(open(sys.argv[1]))['val_top1'])" "$1" 2>/dev/null || echo 0; }
bs_for() { [[ $1 == 336 ]] && echo 64 || echo 32; }   # 336 下 batch 128 会把内存顶到 52GB 掉速 20 倍，实测 64 最快

# ---- 1. 等数据：data/report.md 是数据子代理的交付标志
log "=== 等待 data/report.md（最多 3 小时）"
for i in {1..180}; do
  [[ -f data/report.md ]] && break
  sleep 60
done
if [[ ! -f data/report.md ]]; then log "ABORT: 3 小时内没等到 data/report.md"; exit 1; fi
N_TR=$(count data/train); N_VA=$(count data/val); N_TE=$(count data/test)
log "数据到位：train=$N_TR val=$N_VA test=$N_TE"
if (( N_TR < 300 || N_VA == 0 || N_TE == 0 )); then log "ABORT: 数据量不够或划分缺失"; exit 1; fi

# ---- 2. 冻结骨干 + 线性探针（5 折 CV），224 与 336 并行跑，给分辩率选型出数字，也给微调头初始化
log "=== probe vit-b16 @224 与 @336 并行（4 轮增强）"
for S in 224 336; do
  mkdir -p runs/full_vit-b16_${S}_probe
  $PY train/train.py --data data --backbone vit-b16 --input-size $S --mode probe --probe-rounds 4 \
    --batch $(bs_for $S) --out runs/full_vit-b16_${S}_probe > runs/full_vit-b16_${S}_probe/log.txt 2>&1 &
done
wait
for S in 224 336; do
  grep -E "cv=|Error|Traceback" runs/full_vit-b16_${S}_probe/log.txt | tail -3 | sed "s/^/probe@$S: /" | tee -a "$LOG"
  [[ -f runs/full_vit-b16_${S}_probe/probe.npz ]] || { log "ABORT: probe@$S 失败"; exit 1; }
done

# ---- 3. 微调：探针头初始化，EMA + 余弦 + 早停；224 与 336 并行各训一个，最后按 val 选
log "=== finetune vit-b16 @224 与 @336 并行（epochs $EPOCHS, patience 10, ema 0.999）"
for S in 224 336; do
  mkdir -p runs/full_vit-b16_${S}_ft
  $PY train/train.py --data data --backbone vit-b16 --input-size $S --mode finetune --epochs $EPOCHS --patience 10 --ema 0.999 \
    --batch $(bs_for $S) --init-probe runs/full_vit-b16_${S}_probe/probe.npz \
    --out runs/full_vit-b16_${S}_ft > runs/full_vit-b16_${S}_ft/log.txt 2>&1 &
done
wait
for S in 224 336; do
  grep -E "^epoch|early stop|test\(final|Error|Traceback" runs/full_vit-b16_${S}_ft/log.txt | tail -6 | sed "s/^/ft@$S: /" | tee -a "$LOG"
  [[ -f runs/full_vit-b16_${S}_ft/best.pt ]] || { log "ABORT: finetune@$S 失败"; exit 1; }
done
V224=$(val_of runs/full_vit-b16_224_ft/metrics.json); V336=$(val_of runs/full_vit-b16_336_ft/metrics.json)
if (( $(echo "$V336 > $V224" | bc -l) )); then PICK=336; else PICK=224; fi
log "val: @224=$V224  @336=$V336 → 选用 @$PICK"

# ---- 4. 导出 CoreML + 校验：PyTorch 与 CoreML 同图 argmax 必须全一致
log "=== export CoreML（@$PICK）"
$PY train/export_coreml.py --ckpt runs/full_vit-b16_${PICK}_ft/best.pt \
  --out runs/full_vit-b16_${PICK}_ft/FabricPatternNet.mlpackage --check-dir data/test 2>&1 | tee runs/full_vit-b16_${PICK}_ft/export.log | tee -a "$LOG"
PARITY=$(grep -E "^parity" runs/full_vit-b16_${PICK}_ft/export.log | tail -1)
AGREE=$(echo "$PARITY" | sed -nE 's/.*agree ([0-9]+)\/([0-9]+).*/\1 \2/p')
if [[ -z "$AGREE" ]]; then log "ABORT: 没有校验结果，不装进 App"; exit 1; fi
if [[ ${AGREE% *} != ${AGREE#* } ]]; then log "ABORT: 校验 argmax 不一致（$PARITY），不装进 App"; exit 1; fi

# ---- 5. 装进 App（PatternNet 看到 FabricPatternNet.mlpackage 就自动生效）
mkdir -p "$(dirname "$OUT_APP")"
rm -rf "$OUT_APP"
cp -R runs/full_vit-b16_${PICK}_ft/FabricPatternNet.mlpackage "$OUT_APP"
echo "$PICK" > runs/full_PICK.txt
log "=== DONE：@$PICK 模型已放到 $OUT_APP（$(du -sh "$OUT_APP" | cut -f1)）。下一步：xcodegen generate + xcodebuild 装机验证"
