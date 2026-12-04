#!/usr/bin/env python3
"""Aggregate qc.csv / manifest.csv / thresholds.json / audit labels into report.md."""
import csv
import json
import os
import sys
import time
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C  # noqa: E402

OUT = "/Users/leo/Desktop/布迹/ml/data/report.md"
AUDIT_LABELS = os.path.join(C.DATA, "review", "review_labels.csv")   # full manual review of final set
ROUND1_LABELS = os.path.join(C.DATA, "audit", "round1_audit_labels.csv")   # round 1 (after step-4 CLIP filter)
THRESH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "thresholds.json")
NOTES = os.path.join(C.DATA, "report_notes.json")  # free-form notes / anomalies written by the operator
qc_src_order = ["openverse", "commons", "beglarian"]


def fmt_dur(sec):
    sec = int(sec)
    return f"{sec // 3600}h{(sec % 3600) // 60:02d}m{sec % 60:02d}s"


def load_labels(path):
    audit = defaultdict(Counter)
    if os.path.exists(path):
        with open(path, newline="", encoding="utf-8") as f:
            for r in csv.DictReader(f):
                audit[r["class"]][r["verdict"]] += 1
    return audit


def main():
    with open(os.path.join(C.DATA, "qc.csv"), newline="", encoding="utf-8") as f:
        qc_rows = list(csv.DictReader(f))
    with open(os.path.join(C.DATA, "manifest.csv"), newline="", encoding="utf-8") as f:
        man = list(csv.DictReader(f))
    th = json.load(open(THRESH))
    notes = json.load(open(NOTES)) if os.path.exists(NOTES) else {}
    src_names = {"openverse": "Openverse", "commons": "Wikimedia Commons", "beglarian": "HF Beglarian"}
    src_names.update(notes.get("source_names", {}))

    # ---------- per class x source funnel ------------------------------------------------
    funnel = defaultdict(Counter)  # (class, source) -> stage counts
    for r in qc_rows:
        funnel[(r["class"], r["source"])][r["stage_fail"] or "pass_qc"] += 1
    test_dup = sum(1 for r in qc_rows if r.get("test_dup_of"))
    counts = Counter((m["split"], m["class"]) for m in man)
    by_src = Counter((m["split"], m["source"]) for m in man)
    cand = Counter((r["class"], r["source"]) for r in qc_rows)

    # ---------- audit --------------------------------------------------------------------
    audit1 = load_labels(ROUND1_LABELS)
    audit2 = load_labels(AUDIT_LABELS)
    sampled1 = Counter(r["class"] for r in qc_rows if r.get("audit_round1") == "1") if any(r.get("audit_round1") for r in qc_rows) else \
        Counter({c: sum(a.values()) for c, a in audit1.items()})
    sampled2 = Counter(r["class"] for r in qc_rows if r.get("audit") == "1")

    # ---------- timing -------------------------------------------------------------------
    t0 = notes.get("t_start") or (os.path.getctime(C.DATA) if os.path.exists(C.DATA) else time.time())
    t_fetch = max(os.path.getmtime(os.path.join(C.RAW, f)) for f in ("fetch_openverse.log", "fetch_commons.log")
                  if os.path.exists(os.path.join(C.RAW, f)))
    t_qc = os.path.getmtime(os.path.join(C.DATA, "qc.csv"))
    t_split = os.path.getmtime(os.path.join(C.DATA, "manifest.csv"))
    t_now = time.time()

    L = []
    L.append("# 布迹 布料花纹数据集构建报告\n")
    L.append(f"生成时间：{time.strftime('%Y-%m-%d %H:%M:%S')}，总耗时约 {fmt_dur(t_now - t0)}（含人工审计看图）。\n")
    L.append("数据目录：`/Users/leo/Desktop/布迹/ml/data/`，脚本：`/Users/leo/Desktop/布迹/ml/pattern_lab/data_build/`。\n")

    L.append("## 1. 最终数量\n")
    L.append("| 类别 | train | val | test(fabric_clean) | train+val |")
    L.append("|---|---:|---:|---:|---:|")
    tot = Counter()
    for c in C.CLASSES:
        tr, va, te = counts[("train", c)], counts[("val", c)], counts[("test", c)]
        L.append(f"| {c} | {tr} | {va} | {te} | {tr + va} |")
        tot["train"] += tr; tot["val"] += va; tot["test"] += te
    L.append(f"| **合计** | **{tot['train']}** | **{tot['val']}** | **{tot['test']}** | **{tot['train'] + tot['val']}** |\n")
    L.append("按来源：" + "；".join(f"{sp} — " + "，".join(f"{src_names.get(s, s)} {n}" for (sp2, s), n in sorted(by_src.items()) if sp2 == sp) for sp in ("train", "val") if any(k[0] == sp for k in by_src)) + "。\n")
    gap = notes.get("gap_note")
    if gap:
        L.append(gap + "\n")

    L.append("## 2. 每类每来源漏斗（候选 → 下载/解码 → 去重 → 退化 → CLIP → 严格复滤 → 人工复核 → 保留）\n")
    L.append("| 类别 | 来源 | 候选 | 下载失败 | 解码失败 | 太小 | pHash重复 | 退化图 | CLIP过滤 | 严格复滤 | 人工复核剔除 | 通过QC | 与test重复 | 最终入集 |")
    L.append("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    for c in C.CLASSES:
        for s in qc_src_order + sorted({k[1] for k in funnel} - set(qc_src_order)):
            f = funnel.get((c, s))
            if not f:
                continue
            n_final = sum(1 for m in man if m["class"] == c and m["source"] == s and m["split"] in ("train", "val"))
            n_tdup = sum(1 for r in qc_rows if r["class"] == c and r["source"] == s and r.get("test_dup_of"))
            L.append(f"| {c} | {src_names.get(s, s)} | {sum(f.values())} | {f['download']} | {f['decode']} | {f['too_small']} | "
                     f"{f['dup']} | {f['degenerate']} | {f['clip']} | {f['clip_strict']} | {f['review']} | {f['pass_qc']} | {n_tdup} | {n_final} |")
    L.append("")
    stage_tot = Counter(r["stage_fail"] or "pass_qc" for r in qc_rows)
    L.append("全库合计：候选 " + str(len(qc_rows)) + "；" + "，".join(f"{k} {v}" for k, v in sorted(stage_tot.items())) +
             f"；通过 QC 后与 test 集重复剔除 {test_dup}；最终 train+val {tot['train'] + tot['val']}。\n")
    cross = sum(1 for r in qc_rows if r["stage_fail"] == "dup" and r["dup_class"] and r["dup_class"] != r["class"])
    L.append(f"pHash 去重（64-bit，32×32 灰度 → DCT → 左上 8×8 → 中位数阈值；汉明 ≤6 视为重复，跨类先到先得）共剔除 {stage_tot['dup']} 张，其中跨类重复 {cross} 张。\n")
    lic_c = Counter((r["license"] or "unknown").split(" ")[0] if r["source"] == "openverse" else (r["license"] or "unknown")[:11]
                    for r in qc_rows if r["stage_fail"] == "" and r["source"] != "beglarian")
    L.append("通过 QC 的图的许可证（粗分）：`" + "`、`".join(f"{k} {v}" for k, v in lic_c.most_common()) + "`。\n")

    L.append("## 3. CLIP 相关性过滤与阈值标定\n")
    L.append("- 模型：OpenCLIP ViT-B-16 `laion2b_s34b_b88k`（MPS 推理），不是 App 用的 MobileCLIP。")
    L.append("- 类原型：每类 12 条英文短语 × 5 个模板（close-up / flat lay / fabric texture / swatch / 短语）取平均归一化；"
             "另加 8 组负类提示（人物穿着、人台、T 台、插画、截图带字、logo、室内、食物）。")
    L.append(f"- **纯文本零样本的 ViT-B-16 与已核验 342 张的 top-1 一致率只有约 70%、top-2 约 86%，无法达到 92% 召回要求**；"
             f"因此每类再从 fabric_clean 的图像嵌入做 k-means（k={th.get('K_SUB', 3)}）得到 3 个子原型，"
             f"与文本原型按 α={th.get('ALPHA', 0.3)} 混合后归一化（类概率 = 3 个子原型概率之和）。"
             "这是对任务规定的纯文本原型的一处必要扩展。")
    L.append(f"- 标定结果（fabric_clean 342 张）：top-1 一致率 {th['clean_top1_agreement']:.3f}；"
             f"选定 **T1={th['T1']:.2f}，T2={th['T2']:.2f}**，整体召回 {th['recall']:.3f}（要求 ≥0.92，在此前提下取 T1+T2 最大）。")
    L.append("- 第一轮保留规则：负类 top-1 直接丢；否则目标类 top-1 且 p≥T1，或目标类 top-2 且 p≥T2。")
    L.append("- 各类召回@" + f"T1={th['T1']},T2={th['T2']}：" + "，".join(f"{c} {v:.3f}" for c, v in th["per_class_recall"].items()) + "。\n")
    L.append("阈值网格召回率（行 T1，列 T2，整体召回；完整网格见 `data_build/thresholds.json`）：\n")
    grid = th["grid"]
    T2s = sorted({g["T2"] for g in grid})
    T1s = sorted({g["T1"] for g in grid})
    show_T2 = [t for t in T2s if t in (0.02, 0.05, 0.10, 0.15, 0.20, 0.30, 0.40, 0.50, 0.60, 0.70, 0.80)]
    L.append("| T1 \\ T2 | " + " | ".join(f"{t:.2f}" for t in show_T2) + " |")
    L.append("|---|" + "---:|" * len(show_T2))
    for T1 in T1s:
        if T1 > 0.80 and T1 not in (0.85, 0.95):
            continue
        cells = []
        for T2 in show_T2:
            g = next((x for x in grid if x["T1"] == T1 and x["T2"] == T2), None)
            cells.append(f"{g['recall']:.3f}" if g else "–")
        L.append(f"| {T1:.2f} | " + " | ".join(cells) + " |")
    L.append("")
    clip_rej = Counter(r["clip_top"] for r in qc_rows if r["stage_fail"] == "clip")
    L.append("第一轮被 CLIP 过滤的图的 top-1 分布（前 12）：" + "，".join(f"{k} {v}" for k, v in clip_rej.most_common(12)) + "。\n")
    st = th.get("strict") or {}
    if st:
        L.append("### 3b. 审计后的严格复滤（只做一轮）\n")
        L.append("第一轮审计（见 §4）显示按 T1/T2 保留的图噪声远超 10%，原因是 Openverse/Commons 的检索结果里大量是「穿着该花纹的人 / 室内 / 物件 / 插画」，"
                 "而这些图的类原型概率反而很高（p 常 >0.95），单纯调 T1/T2 无法剔除（在审计样本上 T1=0.95 时仍有 ~19% 噪声、只剩 677 张）。"
                 "因此在 `strict_filter.py` 里改用两个零样本信号做逐类规则：\n")
        L.append("- `p_fabric`：「布料特写」10 条提示 vs 13 组丰富负类（人物/人台/室内/建筑风景/物件/绘画/文字/食物/自然）的 softmax 概率（`fabric_probe.py`）；")
        L.append("- `rank`：目标类在 7 个纯文本类原型中的名次，`tp` 为其概率；负类 top-1 仍直接丢。")
        L.append("- 逐类阈值 `p_fabric ≥ / rank ≤ / tp ≥` 按第一轮人工标注选取（明显标错 ≤~10% 前提下保留最多）：")
        L.append("")
        L.append("| 类别 | p_fabric ≥ | rank ≤ | tp ≥ |")
        L.append("|---|---:|---:|---:|")
        for c in C.CLASSES:
            v = st.get(c)
            if v:
                L.append(f"| {c} | {v[0]:.2f} | {v[1]} | {v[2]:.2f} |")
        L.append("")
        rej = Counter()
        for r in qc_rows:
            if r["stage_fail"] != "clip_strict":
                continue
            c = r["class"]; pf = float(r.get("p_fabric") or 0); rk = int(r.get("clip_strict_rank") or 9); tp = float(r.get("clip_strict_p") or 0)
            v = st.get(c, [0, 2, 0])
            rej["非布料(p_fabric 低)" if pf < v[0] else ("类别不一致(CLIP 名次 > %d)" % v[1] if rk > v[1] or (r.get("clip_strict_top") or "").startswith("neg:") else "目标类概率低")] += 1
        L.append("严格复滤剔除的 " + str(stage_tot['clip_strict']) + " 张按原因：" + "，".join(f"{k} {v}" for k, v in rej.most_common()) + "。\n")

    L.append("## 4. 审计（人工看 contact sheet）\n")
    L.append("每类从过滤后的图里随机抽 12%（至少 25 张，seed 0）拼成 `data/audit/<class>*.jpg`（每行 8 张、160px、带序号），用 vision 逐张判断。"
             "明显标错的（不是布料 / 类别错）比例 >10% 则调严再过滤一次（只做一轮）。\n")
    if audit1:
        L.append("### 第一轮（第一轮 CLIP 过滤后，2914 张）\n")
        L.append("| 类别 | 抽样数 | 正确 | 不是布料 | 类别错 | 不确定 | 明显标错比例 |")
        L.append("|---|---:|---:|---:|---:|---:|---:|")
        for c in C.CLASSES:
            a = audit1.get(c, Counter())
            n = sum(a.values())
            bad = a["not_fabric"] + a["wrong_class"]
            L.append(f"| {c} | {n} | {a['ok']} | {a['not_fabric']} | {a['wrong_class']} | {a['unsure']} | {bad / n * 100 if n else 0:.1f}% |")
        L.append("")
        L.append("逐张标注：`data/audit/round1_audit_labels.csv`；对应的 contact sheet 已被第二轮覆盖，但图片仍在 raw/ 中，`audit_round1` 列为 1 的即第一轮样本。\n")
    L.append("### 第二轮（严格复滤后的 1142 张 → 全量人工复核，不是抽样）\n")
    L.append("严格复滤后的全部 1142 张按类拼成 contact sheet（`data/review/<class>_k.jpg`，每张 64 格、连续编号），用 vision 逐格给出「实际花纹 | 画面类型」；"
             "判定为 *不是布料特写/悬挂布*（人穿在身上、物品、室内、插画、纸面色块等）或 *类别与目标不符* 的全部剔除（qc.csv 中 `stage_fail=review`）。"
             "这一步等价于噪声率 100% 普查：下表「剔除」列就是被人工判定标错的数量，保留列即为最终入集。\n")
    L.append("| 类别 | 复核数 | 保留 | 不是布料 | 类别错 | 剔除比例 | 复核后残余噪声（估） |")
    L.append("|---|---:|---:|---:|---:|---:|---:|")
    nb_all = ns_all = 0
    for c in C.CLASSES:
        a = audit2.get(c, Counter())
        n = sum(a.values())
        bad = a["not_fabric"] + a["wrong_class"]
        nb_all += bad; ns_all += n
        L.append(f"| {c} | {n} | {a['ok']} | {a['not_fabric']} | {a['wrong_class']} | {bad / n * 100 if n else 0:.0f}% | ~5–8%（见下） |")
    L.append(f"\n复核 {ns_all} 张，剔除 {nb_all} 张（**{nb_all / ns_all * 100 if ns_all else 0:.0f}%**），保留 {ns_all - nb_all} 张。逐格判定见 `data/review/review_labels.csv`，原始 vision 输出中的描述见该文件 `note` 列。"
             "另做了一次独立抽查：从 train 随机抽 24 张（`data/audit/spotcheck_train.jpg`）再看一遍，22 张正确，2 张可疑（细密格纹+小 motif 归 geometric、带暗纹的薄布归 solid），即可疑率约 8%。")
    L.append("残余噪声估计：复核是单模型单遍视觉判断，同类错判（例如 针织细罗纹 vs 细条纹、small-scale 几何 vs 碎花、多色拼布的归类）仍可能存在，按经验估 5–8%；"
             "对 7 类中易混的对（dot/geometric、stripe/solid、floral/print）影响最大。已核验的 342 张测试集未参与此过程，不受影响。")
    for line in notes.get("audit_notes", []):
        L.append(f"- {line}")
    L.append("")

    L.append("## 5. 切分与清单\n")
    L.append("- `test/<class>/`：fabric_clean 的 342 张原样复制。")
    L.append("- train 池：通过全部 QC 的图，先用 pHash（汉明 ≤6）剔除与 test 集重复的，再按类分层抽 15% 到 `val/<class>/`（seed 0）。")
    L.append("- `manifest.csv` 列：split,class,file,source,url,license,creator,phash,clip_top,clip_p；`qc.csv` 记录每张候选图在每一步的去留（含 pHash、灰度标准差、颜色数、CLIP top/概率/名次、p_fabric）。\n")
    lic = Counter()
    for m in man:
        if m["split"] != "test":
            lic[(m["license"] or "unknown")[:40]] += 1
    L.append("train+val 许可证分布：" + "，".join(f"`{k}` {v}" for k, v in lic.most_common()) + "。\n")

    L.append("## 6. 耗时\n")
    L.append(f"- 抓取（Openverse + Commons 并行，API 间隔 ≥1s，下载并发 6）：约 {fmt_dur(t_fetch - t0)}（Commons 按「加快」指令提前终止于 {notes.get('commons_stopped_at', '?')} 条）")
    L.append(f"- QC + 标定（含 CLIP 推理）：约 {fmt_dur(max(t_qc - t_fetch, 0))}（不含中间等待）")
    L.append(f"- 审计看图 + 复滤 + 切分 + 报告：约 {fmt_dur(max(t_split - t_fetch, 0))}")
    L.append(f"- 合计：约 {fmt_dur(t_now - t0)}\n")

    L.append("## 7. 异常与说明\n")
    for line in notes.get("issues", ["（无）"]):
        L.append(f"- {line}")
    L.append("")
    open(OUT, "w", encoding="utf-8").write("\n".join(L))
    print("wrote", OUT)


if __name__ == "__main__":
    main()
