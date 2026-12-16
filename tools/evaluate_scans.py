#!/usr/bin/env python3
"""Validate exported Metal Scanner PoC JSON records and generate method-wise evaluation reports.

Covers:
- AT-08: Round-trip verification of exported scan JSON (images, features, local/AI results, ground truth)
- AT-10 & Req 9.1/9.2: Method-wise accuracy, predicted-only accuracy, coverage, unknown rate,
  confusion matrix, per-class precision/recall/F1, specimen vs. scan count separation, and timing stats.
"""

from __future__ import annotations

import argparse
import base64
import csv
import json
import math
import statistics
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

ALL_CLASSES: tuple[str, ...] = (
    "carbon_steel",
    "stainless",
    "aluminum",
    "copper",
    "brass",
    "titanium",
    "non_metal",
    "unknown",
)
GROUND_TRUTH_CLASSES: tuple[str, ...] = ALL_CLASSES[:-1]
MAJOR_METALS: frozenset[str] = frozenset(
    {"carbon_steel", "stainless", "aluminum", "copper", "brass", "titanium"}
)
SILVER_METALS: tuple[str, ...] = ("carbon_steel", "stainless", "aluminum", "titanium")


class ScanValidationError(ValueError):
    """Raised when an exported scan JSON violates the v1 schema."""


def validate_scan_record(record: dict[str, Any], source_label: str = "<memory>") -> None:
    if not isinstance(record, dict):
        raise ScanValidationError(f"{source_label}: root must be a JSON object")

    schema_version = record.get("schema_version")
    if not isinstance(schema_version, str) or not (schema_version.startswith("1.") or schema_version.startswith("2.")):
        raise ScanValidationError(f"{source_label}: unsupported schema_version={schema_version!r}")

    scan_id = record.get("scan_id")
    if not isinstance(scan_id, str) or not scan_id.strip():
        raise ScanValidationError(f"{source_label}: missing scan_id")

    images = record.get("images")
    if not isinstance(images, dict):
        raise ScanValidationError(f"{source_label}: missing images object")
    for field in ("ambient_roi_jpeg_base64", "flash_roi_jpeg_base64"):
        raw_b64 = images.get(field)
        if not isinstance(raw_b64, str) or not raw_b64:
            raise ScanValidationError(f"{source_label}: missing {field}")
        try:
            decoded = base64.b64decode(raw_b64, validate=True)
        except Exception as exc:  # noqa: BLE001
            raise ScanValidationError(f"{source_label}: invalid base64 in {field}") from exc
        if len(decoded) == 0:
            raise ScanValidationError(f"{source_label}: empty image in {field}")

    features = record.get("features")
    if not isinstance(features, dict) or not {"ambient", "flash", "flash_delta", "magnetic_field"}.issubset(
        features.keys()
    ):
        raise ScanValidationError(f"{source_label}: incomplete features object")

    local_result = record.get("local_result")
    if not isinstance(local_result, dict) or local_result.get("predicted_class") not in ALL_CLASSES:
        raise ScanValidationError(f"{source_label}: invalid local_result.predicted_class")

    ai_result = record.get("ai_result")
    if not isinstance(ai_result, dict) or ai_result.get("status") not in {
        "not_requested",
        "succeeded",
        "refused",
        "failed",
    }:
        raise ScanValidationError(f"{source_label}: invalid ai_result.status")
    ai_class = ai_result.get("predicted_class")
    if ai_class is not None and ai_class not in ALL_CLASSES:
        raise ScanValidationError(f"{source_label}: invalid ai_result.predicted_class={ai_class!r}")

    gt = record.get("ground_truth")
    if not isinstance(gt, dict) or gt.get("status") not in {"unconfirmed", "confirmed"}:
        raise ScanValidationError(f"{source_label}: invalid ground_truth")
    if gt["status"] == "confirmed":
        if gt.get("material_class") not in GROUND_TRUTH_CLASSES:
            raise ScanValidationError(
                f"{source_label}: confirmed ground_truth must have one of the 7 concrete classes"
            )
    else:
        if gt.get("material_class") is not None:
            raise ScanValidationError(f"{source_label}: unconfirmed ground_truth must have null material_class")


def load_scans(paths: list[Path]) -> list[dict[str, Any]]:
    files: list[Path] = []
    for path in paths:
        if path.is_dir():
            files.extend(sorted(path.rglob("*.json")))
        elif path.is_file():
            files.append(path)
        else:
            raise FileNotFoundError(f"Path not found: {path}")

    records: list[dict[str, Any]] = []
    for file_path in files:
        with file_path.open("r", encoding="utf-8") as fh:
            payload = json.load(fh)
        if isinstance(payload, list):
            for idx, item in enumerate(payload):
                validate_scan_record(item, source_label=f"{file_path}[{idx}]")
                records.append(item)
        else:
            validate_scan_record(payload, source_label=str(file_path))
            records.append(payload)
    return records


@dataclass(frozen=True)
class ClassMetrics:
    label: str
    support: int
    predicted_count: int
    true_positive: int
    precision: float | None
    recall: float | None
    f1: float | None


@dataclass(frozen=True)
class MethodEvaluation:
    method_name: str
    total_confirmed: int
    evaluated_count: int
    not_run_or_failed_count: int
    predicted_non_unknown_count: int
    unknown_count: int
    coverage: float | None
    unknown_rate: float | None
    metal_vs_non_metal_overall_accuracy: float | None
    major_6_metals_overall_accuracy: float | None
    all_7_classes_overall_accuracy: float | None
    predicted_only_accuracy: float | None
    class_metrics: list[ClassMetrics]
    confusion_matrix: dict[str, dict[str, int]]
    latency_ms_mean: float | None
    latency_ms_median: float | None
    latency_ms_max: float | None


def _safe_ratio(num: int, den: int) -> float | None:
    return (num / den) if den > 0 else None


def _is_metal_binary(label: str) -> str | None:
    if label in MAJOR_METALS:
        return "metal"
    if label == "non_metal":
        return "non_metal"
    return None


def evaluate_method(records: list[dict[str, Any]], method: str) -> MethodEvaluation:
    """Evaluates `local`, `coreml`, or `external_ai` on ground-truth-confirmed scans."""
    confirmed = [r for r in records if r["ground_truth"]["status"] == "confirmed"]
    pairs: list[tuple[str, str]] = []
    latencies: list[float] = []
    not_run_or_failed = 0

    for rec in confirmed:
        gt_label: str = rec["ground_truth"]["material_class"]
        if method == "local":
            local = rec["local_result"]
            if local.get("status") != "succeeded":
                not_run_or_failed += 1
                continue
            pred = local["predicted_class"]
            pairs.append((gt_label, pred))
            if isinstance(local.get("inference_duration_ms"), (int, float)):
                latencies.append(float(local["inference_duration_ms"]))
        elif method == "external_ai":
            ai = rec["ai_result"]
            status = ai.get("status")
            if status == "succeeded":
                pred = ai["predicted_class"]
                pairs.append((gt_label, pred))
            elif status == "refused":
                pairs.append((gt_label, "unknown"))
            else:
                not_run_or_failed += 1
                continue
            if isinstance(ai.get("response_duration_ms"), (int, float)):
                latencies.append(float(ai["response_duration_ms"]))
        elif method == "coreml":
            ml = rec.get("coreml_result")
            if not isinstance(ml, dict) or ml.get("status") != "predicted":
                not_run_or_failed += 1
                continue
            pred = ml.get("predicted_class")
            if pred not in ALL_CLASSES:
                not_run_or_failed += 1
                continue
            pairs.append((gt_label, pred))
            if isinstance(ml.get("inference_duration_ms"), (int, float)):
                latencies.append(float(ml["inference_duration_ms"]))
        elif method == "refined":
            ref = rec.get("refined_result")
            if not isinstance(ref, dict):
                not_run_or_failed += 1
                continue
            pred = ref.get("predicted_class")
            if pred not in ALL_CLASSES:
                not_run_or_failed += 1
                continue
            pairs.append((gt_label, pred))
        else:
            raise ValueError(f"Unknown method: {method}")

    evaluated = len(pairs)
    unknown_count = sum(1 for _, pred in pairs if pred == "unknown")
    predicted_non_unknown = evaluated - unknown_count

    # Overall accuracy across all 7 classes (unknown counts as incorrect)
    all_correct = sum(1 for gt, pred in pairs if gt == pred)

    # Metal vs non-metal overall accuracy (unknown counts as incorrect)
    binary_correct = sum(
        1
        for gt, pred in pairs
        if _is_metal_binary(pred) is not None and _is_metal_binary(gt) == _is_metal_binary(pred)
    )

    # Major 6 metals overall accuracy (unknown counts as incorrect)
    metal_pairs = [(gt, pred) for gt, pred in pairs if gt in MAJOR_METALS]
    metal_correct = sum(1 for gt, pred in metal_pairs if gt == pred)

    # Predicted-only accuracy (excluding unknown)
    non_unknown_pairs = [(gt, pred) for gt, pred in pairs if pred != "unknown"]
    non_unknown_correct = sum(1 for gt, pred in non_unknown_pairs if gt == pred)

    # Confusion matrix & per-class metrics
    confusion: dict[str, dict[str, int]] = {
        gt_cls: {pred_cls: 0 for pred_cls in ALL_CLASSES} for gt_cls in GROUND_TRUTH_CLASSES
    }
    for gt, pred in pairs:
        confusion[gt][pred] += 1

    class_metrics: list[ClassMetrics] = []
    for cls in GROUND_TRUTH_CLASSES:
        support = sum(1 for gt, _ in pairs if gt == cls)
        pred_cnt = sum(1 for _, pred in pairs if pred == cls)
        tp = confusion[cls][cls]
        prec = _safe_ratio(tp, pred_cnt)
        rec = _safe_ratio(tp, support)
        f1 = (2 * prec * rec / (prec + rec)) if (prec is not None and rec is not None and (prec + rec) > 0) else None
        class_metrics.append(
            ClassMetrics(
                label=cls,
                support=support,
                predicted_count=pred_cnt,
                true_positive=tp,
                precision=prec,
                recall=rec,
                f1=f1,
            )
        )

    return MethodEvaluation(
        method_name=method,
        total_confirmed=len(confirmed),
        evaluated_count=evaluated,
        not_run_or_failed_count=not_run_or_failed,
        predicted_non_unknown_count=predicted_non_unknown,
        unknown_count=unknown_count,
        coverage=_safe_ratio(predicted_non_unknown, evaluated),
        unknown_rate=_safe_ratio(unknown_count, evaluated),
        metal_vs_non_metal_overall_accuracy=_safe_ratio(binary_correct, evaluated),
        major_6_metals_overall_accuracy=_safe_ratio(metal_correct, len(metal_pairs)),
        all_7_classes_overall_accuracy=_safe_ratio(all_correct, evaluated),
        predicted_only_accuracy=_safe_ratio(non_unknown_correct, len(non_unknown_pairs)),
        class_metrics=class_metrics,
        confusion_matrix=confusion,
        latency_ms_mean=round(statistics.mean(latencies), 2) if latencies else None,
        latency_ms_median=round(statistics.median(latencies), 2) if latencies else None,
        latency_ms_max=round(max(latencies), 2) if latencies else None,
    )


@dataclass(frozen=True)
class SelectiveMetrics:
    sample_count: int
    aurc: float | None
    excess_aurc: float | None
    coverage_at_risk_05: float | None
    ece: float | None
    optimal_temperature: float | None
    ece_after_temperature_scaling: float | None


@dataclass(frozen=True)
class GroupEvaluationSummary:
    group_field: str
    group_count: int
    unlabeled_group_count: int
    per_group_accuracy: dict[str, float]
    macro_group_accuracy: float | None
    per_group_coverage: dict[str, float]
    macro_group_coverage: float | None


def compute_macro_f1(evaluation: MethodEvaluation) -> float | None:
    f1s = [cm.f1 for cm in evaluation.class_metrics if cm.support > 0 and cm.f1 is not None]
    return statistics.mean(f1s) if f1s else None


def compute_ece(confidences: list[float], correct_flags: list[int], num_bins: int = 10) -> float | None:
    n = len(confidences)
    if n == 0:
        return None
    ece = 0.0
    for b in range(num_bins):
        lo = b / num_bins
        hi = (b + 1) / num_bins
        indices = [
            i for i, c in enumerate(confidences)
            if (lo <= c <= hi if b == num_bins - 1 else lo <= c < hi)
        ]
        if not indices:
            continue
        bin_acc = sum(correct_flags[i] for i in indices) / len(indices)
        bin_conf = sum(confidences[i] for i in indices) / len(indices)
        ece += (len(indices) / n) * abs(bin_acc - bin_conf)
    return round(ece, 6)


def _temperature_scaled_probs(score_map: dict[str, float], temperature: float) -> dict[str, float]:
    eps = 1e-9
    logits = {k: math.log(max(eps, float(v))) / max(0.05, temperature) for k, v in score_map.items()}
    max_l = max(logits.values())
    exps = {k: math.exp(v - max_l) for k, v in logits.items()}
    total = sum(exps.values())
    return {k: v / total for k, v in exps.items()} if total > 0 else score_map


def fit_temperature_scaling(
    scored_samples: list[tuple[str, dict[str, float]]],
) -> tuple[float, float | None]:
    """Finds scalar temperature T > 0 minimizing NLL on multi-class probability dictionaries."""
    if not scored_samples:
        return 1.0, None

    best_t = 1.0
    best_nll = float("inf")
    # Coarse-to-fine grid search over T in [0.2, 5.0]
    for step in range(20, 501, 5):
        t = step / 100.0
        nll = 0.0
        for gt, scores in scored_samples:
            probs = _temperature_scaled_probs(scores, t)
            p_gt = max(1e-9, probs.get(gt, 1e-9))
            nll -= math.log(p_gt)
        if nll < best_nll:
            best_nll = nll
            best_t = t

    confs: list[float] = []
    flags: list[int] = []
    for gt, scores in scored_samples:
        probs = _temperature_scaled_probs(scores, best_t)
        top_cls, top_conf = max(probs.items(), key=lambda kv: kv[1])
        confs.append(top_conf)
        flags.append(1 if top_cls == gt else 0)
    return round(best_t, 3), compute_ece(confs, flags)


def compute_selective_metrics(records: list[dict[str, Any]], method: str = "coreml") -> SelectiveMetrics:
    """Computes Risk-Coverage AURC, Excess-AURC, Coverage@Risk<=5%, ECE, and Temperature Scaling."""
    confirmed = [r for r in records if r["ground_truth"]["status"] == "confirmed"]
    scored_items: list[tuple[float, int]] = []  # (confidence, is_correct)
    prob_maps: list[tuple[str, dict[str, float]]] = []

    for rec in confirmed:
        gt = rec["ground_truth"]["material_class"]
        if method == "coreml":
            ml = rec.get("coreml_result")
            if not isinstance(ml, dict) or ml.get("status") != "predicted":
                continue
            scores = ml.get("class_scores")
            if not isinstance(scores, dict) or not scores:
                continue
            valid_scores = {k: float(v) for k, v in scores.items() if k in GROUND_TRUTH_CLASSES and isinstance(v, (int, float))}
            if not valid_scores:
                continue
            top_cls, top_conf = max(valid_scores.items(), key=lambda kv: kv[1])
            scored_items.append((min(1.0, max(0.0, top_conf)), 1 if top_cls == gt else 0))
            prob_maps.append((gt, valid_scores))
        elif method == "refined":
            ref = rec.get("refined_result")
            if not isinstance(ref, dict):
                continue
            top_cands = ref.get("top_candidates")
            if not isinstance(top_cands, list) or not top_cands:
                continue
            valid_scores = {
                c["material_class"]: float(c["score"])
                for c in top_cands
                if isinstance(c, dict) and c.get("material_class") in GROUND_TRUTH_CLASSES
            }
            if not valid_scores:
                continue
            top_cls, top_conf = max(valid_scores.items(), key=lambda kv: kv[1])
            scored_items.append((min(1.0, max(0.0, top_conf)), 1 if top_cls == gt else 0))
            prob_maps.append((gt, valid_scores))

    n = len(scored_items)
    if n == 0:
        return SelectiveMetrics(0, None, None, None, None, None, None)

    # Sort descending by confidence for Risk-Coverage curve (Geifman & El-Yaniv, 2017)
    ranked = sorted(scored_items, key=lambda item: item[0], reverse=True)
    cum_errors = 0
    risks: list[float] = []
    cov_at_risk_05 = 0.0
    for idx, (_, is_correct) in enumerate(ranked, start=1):
        if not is_correct:
            cum_errors += 1
        risk = cum_errors / idx
        cov = idx / n
        risks.append(risk)
        if risk <= 0.05:
            cov_at_risk_05 = cov

    aurc = sum(risks) / n
    # Optimal oracle AURC (all correct predictions ranked first, all errors last)
    overall_error = cum_errors / n
    oracle_aurc = (
        overall_error + (1.0 - overall_error) * math.log(1.0 - overall_error)
        if overall_error < 1.0
        else 1.0
    )
    e_aurc = max(0.0, aurc - oracle_aurc)

    ece_before = compute_ece([c for c, _ in scored_items], [f for _, f in scored_items])
    opt_t, ece_after = fit_temperature_scaling(prob_maps)

    return SelectiveMetrics(
        sample_count=n,
        aurc=round(aurc, 6),
        excess_aurc=round(e_aurc, 6),
        coverage_at_risk_05=round(cov_at_risk_05, 4),
        ece=ece_before,
        optimal_temperature=opt_t,
        ece_after_temperature_scaling=ece_after,
    )


def evaluate_by_group(
    records: list[dict[str, Any]],
    method: str,
    group_field: str = "specimen_id",
) -> GroupEvaluationSummary:
    """Computes leakage-aware group-wise accuracy & coverage (LOSO by specimen_id / LOEO by lighting_env_id)."""
    confirmed = [r for r in records if r["ground_truth"]["status"] == "confirmed"]
    grouped: dict[str, list[dict[str, Any]]] = defaultdict(list)
    unlabeled = 0
    for rec in confirmed:
        prov = rec.get("provenance") if isinstance(rec.get("provenance"), dict) else {}
        gval = prov.get(group_field)
        if isinstance(gval, str) and gval.strip():
            grouped[gval.strip()].append(rec)
        else:
            unlabeled += 1

    per_acc: dict[str, float] = {}
    per_cov: dict[str, float] = {}
    for gname, grecs in sorted(grouped.items()):
        ev = evaluate_method(grecs, method)
        if ev.all_7_classes_overall_accuracy is not None:
            per_acc[gname] = round(ev.all_7_classes_overall_accuracy, 4)
        if ev.coverage is not None:
            per_cov[gname] = round(ev.coverage, 4)

    return GroupEvaluationSummary(
        group_field=group_field,
        group_count=len(grouped),
        unlabeled_group_count=unlabeled,
        per_group_accuracy=per_acc,
        macro_group_accuracy=round(statistics.mean(per_acc.values()), 4) if per_acc else None,
        per_group_coverage=per_cov,
        macro_group_coverage=round(statistics.mean(per_cov.values()), 4) if per_cov else None,
    )


def render_ablation_comparison_markdown(
    experiments: list[tuple[str, list[dict[str, Any]]]],
    method: str = "coreml",
) -> str:
    """Renders a side-by-side ablation table comparing Exp 0..Exp 5 on Macro-F1, LOSO/LOEO, AURC, and ECE."""
    lines = [
        f"# アブレーション比較レポート（対象方式: `{method}`）",
        "",
        "| 実験名 | 確認済件数 | Macro-F1 | 7クラス正解率 | カバレッジ | LOSO平均正解率 | LOEO平均正解率 | AURC (↓) | E-AURC (↓) | ECE (↓) |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for exp_name, recs in experiments:
        ev = evaluate_method(recs, method)
        macro_f1 = compute_macro_f1(ev)
        loso = evaluate_by_group(recs, method, "specimen_id")
        loeo = evaluate_by_group(recs, method, "lighting_env_id")
        sel = compute_selective_metrics(recs, method) if method in ("coreml", "refined") else SelectiveMetrics(0, None, None, None, None, None, None)
        aurc_s = f"{sel.aurc:.4f}" if sel.aurc is not None else "N/A"
        e_aurc_s = f"{sel.excess_aurc:.4f}" if sel.excess_aurc is not None else "N/A"
        ece_s = f"{sel.ece:.4f}" if sel.ece is not None else "N/A"
        lines.append(
            f"| {exp_name} | {ev.evaluated_count} | {_fmt_pct(macro_f1)} | "
            f"{_fmt_pct(ev.all_7_classes_overall_accuracy)} | {_fmt_pct(ev.coverage)} | "
            f"{_fmt_pct(loso.macro_group_accuracy)} | {_fmt_pct(loeo.macro_group_accuracy)} | "
            f"{aurc_s} | {e_aurc_s} | {ece_s} |"
        )
    lines.append("")
    return "\n".join(lines)


def _fmt_pct(value: float | None) -> str:
    return f"{value * 100:.1f}%" if value is not None else "N/A"


def _fmt_ms(value: float | None) -> str:
    return f"{value:.2f} ms" if value is not None else "N/A"


def render_markdown_report(records: list[dict[str, Any]]) -> str:
    confirmed = [r for r in records if r["ground_truth"]["status"] == "confirmed"]
    unconfirmed = [r for r in records if r["ground_truth"]["status"] != "confirmed"]

    specimen_ids = [
        r.get("provenance", {}).get("specimen_id")
        for r in confirmed
        if isinstance(r.get("provenance"), dict) and r.get("provenance", {}).get("specimen_id")
    ]
    unique_specimens = len(set(specimen_ids))
    gt_counts = Counter(r["ground_truth"]["material_class"] for r in confirmed)

    local_eval = evaluate_method(records, "local")
    coreml_eval = evaluate_method(records, "coreml")
    ai_eval = evaluate_method(records, "external_ai")
    has_coreml = coreml_eval.evaluated_count > 0

    lines: list[str] = [
        "# Metal Scanner PoC 評価レポート",
        "",
        "> **免責事項**: 本レポートは一次推定 PoC の検証集計であり、化学組成分析・材料証明ではありません。",
        "",
        "## 1. データセット概要",
        "",
        f"- 読み込みスキャン総数: **{len(records)}**",
        f"- 正解確認済み（精度集計対象）: **{len(confirmed)}**",
        f"- 正解未確認（精度集計から除外）: **{len(unconfirmed)}**",
        f"- `specimen_id` 付き確認済みスキャン数: **{len(specimen_ids)}**（ユニーク試料数: **{unique_specimens}**）",
        "",
    ]

    if len(specimen_ids) < len(confirmed):
        lines.append(
            "- 注意: 一部の確認済みスキャンに `provenance.specimen_id` が未設定です。"
            "同一試料の重複カウント防止のため、`specimen_id` の付与を推奨します。"
        )
        lines.append("")

    lines.append("### クラス別スキャン数（正解確認済み）")
    lines.append("")
    lines.append("| クラス | スキャン数 |")
    lines.append("| --- | ---: |")
    for cls in GROUND_TRUTH_CLASSES:
        lines.append(f"| `{cls}` | {gt_counts.get(cls, 0)} |")
    lines.append("")

    if has_coreml:
        lines.extend(
            [
                "## 2. 方式別サマリ比較",
                "",
                "| 指標 | 暫定探索目標 | ローカルルール推定 | オンデバイス Core ML (NPU) | 外部マルチモーダルAI |",
                "| --- | --- | ---: | ---: | ---: |",
                f"| 評価対象スキャン数 | — | {local_eval.evaluated_count} | {coreml_eval.evaluated_count} | {ai_eval.evaluated_count} |",
                f"| 未実行 / 失敗件数 | — | {local_eval.not_run_or_failed_count} | {coreml_eval.not_run_or_failed_count} | {ai_eval.not_run_or_failed_count} |",
                f"| 金属/非金属 全件正解率（判定不能=不正解） | ≥98% | {_fmt_pct(local_eval.metal_vs_non_metal_overall_accuracy)} | {_fmt_pct(coreml_eval.metal_vs_non_metal_overall_accuracy)} | {_fmt_pct(ai_eval.metal_vs_non_metal_overall_accuracy)} |",
                f"| 主要6金属 全件正解率（判定不能=不正解） | ≥90% | {_fmt_pct(local_eval.major_6_metals_overall_accuracy)} | {_fmt_pct(coreml_eval.major_6_metals_overall_accuracy)} | {_fmt_pct(ai_eval.major_6_metals_overall_accuracy)} |",
                f"| 7クラス 全件正解率（判定不能=不正解） | — | {_fmt_pct(local_eval.all_7_classes_overall_accuracy)} | {_fmt_pct(coreml_eval.all_7_classes_overall_accuracy)} | {_fmt_pct(ai_eval.all_7_classes_overall_accuracy)} |",
                f"| 判定済み正解率（判定不能を除外） | ≥95% | {_fmt_pct(local_eval.predicted_only_accuracy)} | {_fmt_pct(coreml_eval.predicted_only_accuracy)} | {_fmt_pct(ai_eval.predicted_only_accuracy)} |",
                f"| カバレッジ（判定不能以外の割合） | ≥80% | {_fmt_pct(local_eval.coverage)} | {_fmt_pct(coreml_eval.coverage)} | {_fmt_pct(ai_eval.coverage)} |",
                f"| 判定不能率 (`unknown` / 拒否) | ≤20% | {_fmt_pct(local_eval.unknown_rate)} | {_fmt_pct(coreml_eval.unknown_rate)} | {_fmt_pct(ai_eval.unknown_rate)} |",
                f"| 処理時間（中央値 / 平均 / 最大） | ローカル ≤1000 ms | {_fmt_ms(local_eval.latency_ms_median)} / {_fmt_ms(local_eval.latency_ms_mean)} / {_fmt_ms(local_eval.latency_ms_max)} | {_fmt_ms(coreml_eval.latency_ms_median)} / {_fmt_ms(coreml_eval.latency_ms_mean)} / {_fmt_ms(coreml_eval.latency_ms_max)} | {_fmt_ms(ai_eval.latency_ms_median)} / {_fmt_ms(ai_eval.latency_ms_mean)} / {_fmt_ms(ai_eval.latency_ms_max)} |",
                "",
            ]
        )
    else:
        lines.extend(
            [
                "## 2. 方式別サマリ比較",
                "",
                "| 指標 | 暫定探索目標 | ローカルルール推定 | 外部マルチモーダルAI |",
                "| --- | --- | ---: | ---: |",
                f"| 評価対象スキャン数 | — | {local_eval.evaluated_count} | {ai_eval.evaluated_count} |",
                f"| 未実行 / 失敗件数 | — | {local_eval.not_run_or_failed_count} | {ai_eval.not_run_or_failed_count} |",
                f"| 金属/非金属 全件正解率（判定不能=不正解） | ≥98% | {_fmt_pct(local_eval.metal_vs_non_metal_overall_accuracy)} | {_fmt_pct(ai_eval.metal_vs_non_metal_overall_accuracy)} |",
                f"| 主要6金属 全件正解率（判定不能=不正解） | ≥90% | {_fmt_pct(local_eval.major_6_metals_overall_accuracy)} | {_fmt_pct(ai_eval.major_6_metals_overall_accuracy)} |",
                f"| 7クラス 全件正解率（判定不能=不正解） | — | {_fmt_pct(local_eval.all_7_classes_overall_accuracy)} | {_fmt_pct(ai_eval.all_7_classes_overall_accuracy)} |",
                f"| 判定済み正解率（判定不能を除外） | ≥95% | {_fmt_pct(local_eval.predicted_only_accuracy)} | {_fmt_pct(ai_eval.predicted_only_accuracy)} |",
                f"| カバレッジ（判定不能以外の割合） | ≥80% | {_fmt_pct(local_eval.coverage)} | {_fmt_pct(ai_eval.coverage)} |",
                f"| 判定不能率 (`unknown` / 拒否) | ≤20% | {_fmt_pct(local_eval.unknown_rate)} | {_fmt_pct(ai_eval.unknown_rate)} |",
                f"| 処理時間（中央値 / 平均 / 最大） | ローカル ≤1000 ms | {_fmt_ms(local_eval.latency_ms_median)} / {_fmt_ms(local_eval.latency_ms_mean)} / {_fmt_ms(local_eval.latency_ms_max)} | {_fmt_ms(ai_eval.latency_ms_median)} / {_fmt_ms(ai_eval.latency_ms_mean)} / {_fmt_ms(ai_eval.latency_ms_max)} |",
                "",
            ]
        )

    detail_sections: list[tuple[str, MethodEvaluation]] = [
        ("3. ローカルルール推定 詳細", local_eval),
        ("4. 外部マルチモーダルAI 詳細", ai_eval),
    ]
    if has_coreml:
        detail_sections.append(("5. オンデバイス Core ML (NPU) 詳細", coreml_eval))

    for title, evaluation in detail_sections:
        lines.append(f"## {title}")
        lines.append("")
        lines.append("### クラス別 Precision / Recall / F1")
        lines.append("")
        lines.append("| クラス | Support | Predicted | TP | Precision | Recall | F1 |")
        lines.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: |")
        for cm in evaluation.class_metrics:
            lines.append(
                f"| `{cm.label}` | {cm.support} | {cm.predicted_count} | {cm.true_positive} | "
                f"{_fmt_pct(cm.precision)} | {_fmt_pct(cm.recall)} | {_fmt_pct(cm.f1)} |"
            )
        lines.append("")

        lines.append("### 混同行列（行: 正解 / 列: 推定）")
        lines.append("")
        header = "| 正解 \\ 推定 | " + " | ".join(f"`{c}`" for c in ALL_CLASSES) + " |"
        sep = "| --- | " + " | ".join("---:" for _ in ALL_CLASSES) + " |"
        lines.append(header)
        lines.append(sep)
        for gt_cls in GROUND_TRUTH_CLASSES:
            row_vals = " | ".join(str(evaluation.confusion_matrix[gt_cls][pred_cls]) for pred_cls in ALL_CLASSES)
            lines.append(f"| `{gt_cls}` | {row_vals} |")
        lines.append("")

        # Silver-metal 4-class sub-confusion matrix (carbon_steel, stainless, aluminum, titanium)
        silver_total = sum(
            sum(evaluation.confusion_matrix[g].values()) for g in SILVER_METALS
        )
        if silver_total > 0:
            lines.append("### 銀色金属 4 クラス部分混同行列（識別難所フォーカス）")
            lines.append("")
            s_cols = SILVER_METALS + ("unknown",)
            lines.append("| 正解 \\ 推定 | " + " | ".join(f"`{c}`" for c in s_cols) + " |")
            lines.append("| --- | " + " | ".join("---:" for _ in s_cols) + " |")
            for gt_cls in SILVER_METALS:
                s_vals = " | ".join(str(evaluation.confusion_matrix[gt_cls][p]) for p in s_cols)
                lines.append(f"| `{gt_cls}` | {s_vals} |")
            lines.append("")

    # Selective classification (AURC / ECE / Temperature Scaling) and Group-based LOSO / LOEO summary
    if has_coreml:
        sel = compute_selective_metrics(records, "coreml")
        loso = evaluate_by_group(records, "coreml", "specimen_id")
        loeo = evaluate_by_group(records, "coreml", "lighting_env_id")
        lines.extend(
            [
                "## 6. Selective Classification・校正・グループ別（LOSO / LOEO）評価（Core ML）",
                "",
                f"- Macro-F1: **{_fmt_pct(compute_macro_f1(coreml_eval))}**",
                f"- AURC（↓低いほど棄却順位が優秀）: **{f'{sel.aurc:.4f}' if sel.aurc is not None else 'N/A'}** / Excess-AURC: **{f'{sel.excess_aurc:.4f}' if sel.excess_aurc is not None else 'N/A'}**",
                f"- Coverage @ Risk ≤ 5%: **{_fmt_pct(sel.coverage_at_risk_05)}**",
                f"- ECE（校正前 → Temperature Scaling T={sel.optimal_temperature} 後）: **{f'{sel.ece:.4f}' if sel.ece is not None else 'N/A'} → {f'{sel.ece_after_temperature_scaling:.4f}' if sel.ece_after_temperature_scaling is not None else 'N/A'}**",
                f"- LOSO（`specimen_id` 単位、{loso.group_count} 試験片）マクロ正解率: **{_fmt_pct(loso.macro_group_accuracy)}** / マクロカバレッジ: **{_fmt_pct(loso.macro_group_coverage)}**",
                f"- LOEO（`lighting_env_id` 単位、{loeo.group_count} 環境）マクロ正解率: **{_fmt_pct(loeo.macro_group_accuracy)}** / マクロカバレッジ: **{_fmt_pct(loeo.macro_group_coverage)}**",
                "",
            ]
        )

    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate exported Metal Scanner PoC JSON scans and build an evaluation report."
    )
    parser.add_argument(
        "inputs",
        nargs="*",
        type=Path,
        help="Path(s) to exported scan JSON files or directories containing them.",
    )
    parser.add_argument(
        "--ablation",
        action="append",
        default=[],
        help="Ablation experiment entry in 'Label=path/to/scans' format (repeatable).",
    )
    parser.add_argument(
        "--ablation-method",
        choices=("local", "coreml", "refined", "external_ai"),
        default="coreml",
        help="Target method for --ablation comparison table (default: coreml).",
    )
    parser.add_argument(
        "--output",
        "-o",
        type=Path,
        default=None,
        help="Optional output Markdown report path (defaults to stdout).",
    )
    parser.add_argument(
        "--csv",
        type=Path,
        default=None,
        help="Optional output CSV path for scan-level tabular analysis (FR-17).",
    )
    args = parser.parse_args(argv)

    if args.ablation:
        experiments: list[tuple[str, list[dict[str, Any]]]] = []
        for entry in args.ablation:
            if "=" not in entry:
                print(f"Error: --ablation expects Label=Path, got {entry!r}", file=sys.stderr)
                return 1
            label, path_str = entry.split("=", 1)
            experiments.append((label.strip(), load_scans([Path(path_str.strip())])))
        report = render_ablation_comparison_markdown(experiments, method=args.ablation_method)
        if args.output is not None:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(report, encoding="utf-8")
            print(f"Ablation report written to {args.output} ({len(experiments)} experiments).")
        else:
            print(report)
        return 0

    if not args.inputs:
        parser.error("the following arguments are required: inputs (unless --ablation is used)")

    try:
        records = load_scans(args.inputs)
    except Exception as exc:  # noqa: BLE001
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    if args.csv is not None:
        write_scans_csv(records, args.csv)

    report = render_markdown_report(records)
    if args.output is not None:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(report, encoding="utf-8")
        print(f"Report written to {args.output} ({len(records)} scans processed).")
    else:
        print(report)
    return 0


def write_scans_csv(records: list[dict[str, Any]], output_path: Path) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    fieldnames = [
        "scan_id",
        "schema_version",
        "timestamp",
        "mode",
        "specimen_id",
        "lighting_env_id",
        "calibration_id",
        "captured_bayer_raw",
        "illumination_mode",
        "local_predicted_class",
        "local_latency_ms",
        "coreml_predicted_class",
        "ai_status",
        "ai_predicted_class",
        "ai_latency_ms",
        "ground_truth_status",
        "ground_truth_class",
        "magnetic_delta_ut",
    ]
    with output_path.open("w", encoding="utf-8", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=fieldnames)
        writer.writeheader()
        for r in records:
            prov = r.get("provenance") if isinstance(r.get("provenance"), dict) else {}
            cond = r.get("capture_conditions") if isinstance(r.get("capture_conditions"), dict) else {}
            ml = r.get("coreml_result") if isinstance(r.get("coreml_result"), dict) else {}
            mag = r.get("features", {}).get("magnetic_field", {})
            writer.writerow(
                {
                    "scan_id": r.get("scan_id", ""),
                    "schema_version": r.get("schema_version", ""),
                    "timestamp": r.get("timestamp", ""),
                    "mode": r.get("mode", "identify"),
                    "specimen_id": prov.get("specimen_id") or "",
                    "lighting_env_id": prov.get("lighting_env_id") or "",
                    "calibration_id": prov.get("calibration_id") or "",
                    "captured_bayer_raw": cond.get("captured_bayer_raw") if cond.get("captured_bayer_raw") is not None else "",
                    "illumination_mode": cond.get("illumination_mode") or "",
                    "local_predicted_class": r.get("local_result", {}).get("predicted_class", ""),
                    "local_latency_ms": r.get("local_result", {}).get("inference_duration_ms", ""),
                    "coreml_predicted_class": ml.get("predicted_class") or "",
                    "ai_status": r.get("ai_result", {}).get("status", ""),
                    "ai_predicted_class": r.get("ai_result", {}).get("predicted_class") or "",
                    "ai_latency_ms": r.get("ai_result", {}).get("response_duration_ms") or "",
                    "ground_truth_status": r.get("ground_truth", {}).get("status", ""),
                    "ground_truth_class": r.get("ground_truth", {}).get("material_class") or "",
                    "magnetic_delta_ut": mag.get("delta_micro_tesla") if mag.get("delta_micro_tesla") is not None else "",
                }
            )


if __name__ == "__main__":
    raise SystemExit(main())
