#!/bin/zsh
# 交叉验证 → 最终模型 → 导出 CoreML + 校验 → 拷进 App 工程（不编译、不装机）。
# 用法：EPOCHS=8 FOLDS=4 ./train/run_cv_final.sh
set -u
set -o pipefail
cd "$(dirname "$0")/.."   # ml/
export HF_HUB_OFFLINE=1
PY=./venv/bin/python
LOG=runs/cv_final.log
EPOCHS=${EPOCHS:-8}
FOLDS=${FOLDS:-4}
RUN=runs/cv_vit-b16_224
OUT_APP=../Buji/Resources/Models/FabricPatternNet.mlpackage
log() { echo "$(date +%H:%M:%S) $*" | tee -a "$LOG"; }

log "=== cv 开始：folds=$FOLDS epochs=$EPOCHS（留出集 = data/test 分层切折，其余全部进训练）"
$PY train/train.py --data data --mode cv --folds "$FOLDS" --epochs "$EPOCHS" --out "$RUN" 2>&1 | grep -v Warning | tee -a "$LOG" \
  || { log "ABORT: cv 失败"; exit 1; }

log "=== final 开始（全部数据按 cv 选出的轮数重训）"
$PY train/train.py --data data --mode final --epochs "$EPOCHS" --cv-summary "$RUN/cv_summary.json" --out "$RUN" 2>&1 | grep -v Warning | tee -a "$LOG" \
  || { log "ABORT: final 失败"; exit 1; }

log "=== export CoreML + 校验"
$PY train/export_coreml.py --ckpt "$RUN/final.pt" --out "$RUN/FabricPatternNet.mlpackage" --check-dir data/test 2>&1 | tee "$RUN/export.log" | tee -a "$LOG"
PARITY=$(grep -E "^parity" "$RUN/export.log" | tail -1)
AGREE=$(echo "$PARITY" | sed -nE 's/.*agree ([0-9]+)\/([0-9]+).*/\1 \2/p')
if [[ -z "$AGREE" ]]; then log "ABORT: 没有校验结果，不装进 App"; exit 1; fi
if [[ ${AGREE% *} != ${AGREE#* } ]]; then log "ABORT: 校验 argmax 不一致（$PARITY），不装进 App"; exit 1; fi

log "=== parity 通过（$PARITY），拷进 App 工程"
rm -rf "$OUT_APP"
cp -R "$RUN/FabricPatternNet.mlpackage" "$OUT_APP"
du -sh "$OUT_APP" | tee -a "$LOG"
log "=== 完成：可以编译装机了"
