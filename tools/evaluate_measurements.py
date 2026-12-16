#!/usr/bin/env python3
"""Validate exported Metal Scanner PoC v2.0 measurement JSON records and generate error reports.

Covers:
- AT-14 & Section 12.2: Remaining quantity error evaluation (plate area/weight, H-beam length,
  pipe count, coil weight, scrap weight) with median/p95 error, target pass rate,
  unmeasurable rate (never silently excluded), retake rate, processing duration median/p95, and CSV export.
"""

from __future__ import annotations

import argparse
import base64
import csv
import json
import math
import statistics
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any

VALID_SHAPES: frozenset[str] = frozenset(
    {"steel_plate", "section_steel", "pipe", "round_bar", "metal_coil", "metal_scrap"}
)
VALID_STATUSES: frozenset[str] = frozenset({"unconfirmed", "estimated", "unmeasurable"})


class MeasurementValidationError(ValueError):
    """Raised when an exported measurement JSON violates the v2.0 schema."""


def validate_measurement_record(record: dict[str, Any], source_label: str = "<memory>") -> None:
    if not isinstance(record, dict):
        raise MeasurementValidationError(f"{source_label}: root must be a JSON object")

    schema_version = record.get("schema_version")
    if not isinstance(schema_version, str) or not schema_version.startswith("2."):
        raise MeasurementValidationError(f"{source_label}: unsupported schema_version={schema_version!r}")

    measurement_id = record.get("measurement_id")
    if not isinstance(measurement_id, str) or not measurement_id.strip():
        raise MeasurementValidationError(f"{source_label}: missing measurement_id")

    shape_type = record.get("shape_type")
    if shape_type not in VALID_SHAPES:
        raise MeasurementValidationError(f"{source_label}: invalid shape_type={shape_type!r}")

    status = record.get("status")
    if status not in VALID_STATUSES:
        raise MeasurementValidationError(f"{source_label}: invalid status={status!r}")

    img_b64 = record.get("image_jpeg_base64")
    if img_b64 is not None and img_b64 != "":
        if not isinstance(img_b64, str):
            raise MeasurementValidationError(f"{source_label}: invalid image_jpeg_base64 type")
        try:
            base64.b64decode(img_b64, validate=True)
        except Exception as exc:  # noqa: BLE001
            raise MeasurementValidationError(f"{source_label}: invalid base64 image") from exc

    gt = record.get("ground_truth")
    if not isinstance(gt, dict) or gt.get("confirmation_status") not in {"unconfirmed", "confirmed"}:
        raise MeasurementValidationError(f"{source_label}: invalid ground_truth")


def load_measurements(paths: list[Path]) -> list[dict[str, Any]]:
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
                validate_measurement_record(item, source_label=f"{file_path}[{idx}]")
                records.append(item)
        else:
            validate_measurement_record(payload, source_label=str(file_path))
            records.append(payload)
    return records


def percentile(values: list[float], p: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    if len(ordered) == 1:
        return ordered[0]
    rank = (p / 100.0) * (len(ordered) - 1)
    lo = math.floor(rank)
    hi = math.ceil(rank)
    if lo == hi:
        return ordered[lo]
    frac = rank - lo
    return ordered[lo] + frac * (ordered[hi] - ordered[lo])


def compute_error_metric(estimated: float, actual: float) -> tuple[float, bool]:
    """Returns (error_value, is_relative_percent).
    Per Section 12.2: abs(est - actual) / abs(actual) * 100, falling back to absolute error when actual == 0.
    """
    if actual == 0:
        return abs(estimated - actual), False
    return (abs(estimated - actual) / abs(actual)) * 100.0, True


@dataclass(frozen=True)
class MetricSummary:
    metric_label: str
    shape_type: str
    target_threshold: float
    unit: str
    total_confirmed_records: int
    evaluated_count: int
    unmeasurable_or_missing_count: int
    pass_count: int
    pass_rate_of_confirmed: float | None
    median_error: float | None
    p95_error: float | None
    max_error: float | None
    zero_actual_abs_errors: list[float]


def evaluate_metric(
    records: list[dict[str, Any]],
    shape_type: str,
    metric_label: str,
    est_key: str,
    actual_key: str,
    target_threshold: float,
    unit: str = "%",
    is_absolute_only: bool = False,
) -> MetricSummary:
    shape_confirmed = [
        r
        for r in records
        if r["shape_type"] == shape_type
        and r["ground_truth"]["confirmation_status"] == "confirmed"
        and r["ground_truth"].get(actual_key) is not None
    ]

    rel_errors: list[float] = []
    zero_abs_errors: list[float] = []
    unmeasurable_or_missing = 0
    pass_count = 0

    for rec in shape_confirmed:
        actual_val = float(rec["ground_truth"][actual_key])
        if rec["status"] == "unmeasurable":
            unmeasurable_or_missing += 1
            continue

        est_raw = rec.get(est_key)
        # For scrap weight, use midpoint of weight range if estimated_weight_kg is absent
        if est_raw is None and shape_type == "metal_scrap" and est_key == "estimated_weight_kg":
            w_min = rec.get("weight_range_min_kg")
            w_max = rec.get("weight_range_max_kg")
            if isinstance(w_min, (int, float)) and isinstance(w_max, (int, float)):
                est_raw = 0.5 * (float(w_min) + float(w_max))

        if est_raw is None:
            unmeasurable_or_missing += 1
            continue

        est_val = float(est_raw)
        if is_absolute_only:
            err = abs(est_val - actual_val)
            rel_errors.append(err)
            if err <= target_threshold + 1e-9:
                pass_count += 1
        else:
            err, is_rel = compute_error_metric(est_val, actual_val)
            if is_rel:
                rel_errors.append(err)
                if err <= target_threshold + 1e-9:
                    pass_count += 1
            else:
                zero_abs_errors.append(err)
                if err <= target_threshold + 1e-9:
                    pass_count += 1

    total = len(shape_confirmed)
    evaluated = len(rel_errors) + len(zero_abs_errors)
    return MetricSummary(
        metric_label=metric_label,
        shape_type=shape_type,
        target_threshold=target_threshold,
        unit=unit,
        total_confirmed_records=total,
        evaluated_count=evaluated,
        unmeasurable_or_missing_count=unmeasurable_or_missing,
        pass_count=pass_count,
        pass_rate_of_confirmed=(pass_count / total) if total > 0 else None,
        median_error=round(statistics.median(rel_errors), 3) if rel_errors else None,
        p95_error=round(percentile(rel_errors, 95.0), 3) if rel_errors else None,
        max_error=round(max(rel_errors), 3) if rel_errors else None,
        zero_actual_abs_errors=zero_abs_errors,
    )


def _fmt_pct(value: float | None) -> str:
    return f"{value * 100:.1f}%" if value is not None else "N/A"


def _fmt_num(value: float | None, suffix: str = "") -> str:
    return f"{value:.2f}{suffix}" if value is not None else "N/A"


def render_markdown_report(records: list[dict[str, Any]]) -> str:
    total = len(records)
    confirmed = [r for r in records if r["ground_truth"]["confirmation_status"] == "confirmed"]
    unconfirmed = [r for r in records if r["ground_truth"]["confirmation_status"] != "confirmed"]
    unmeasurable = [r for r in records if r["status"] == "unmeasurable"]
    retake_records = [r for r in records if isinstance(r.get("retake_count"), int) and r["retake_count"] > 0]
    durations = [
        float(r["processing_duration_ms"])
        for r in records
        if isinstance(r.get("processing_duration_ms"), (int, float))
    ]

    unmeasurable_rate = (len(unmeasurable) / total) if total > 0 else None
    success_rate = ((total - len(unmeasurable)) / total) if total > 0 else None
    retake_rate = (len(retake_records) / total) if total > 0 else None

    summaries = [
        evaluate_metric(records, "steel_plate", "平置き鋼板 残存面積", "area_m2", "actual_area_m2", 2.0, "%"),
        evaluate_metric(records, "steel_plate", "鋼板 推定重量", "estimated_weight_kg", "actual_weight_kg", 3.0, "%"),
        evaluate_metric(records, "section_steel", "H形鋼・形鋼 長さ", "total_length_m", "actual_length_m", 2.0, "%"),
        evaluate_metric(records, "pipe", "パイプ 本数（絶対誤差）", "count", "actual_count", 0.0, "本", is_absolute_only=True),
        evaluate_metric(records, "metal_coil", "金属コイル 重量", "estimated_weight_kg", "actual_weight_kg", 5.0, "%"),
        evaluate_metric(records, "metal_scrap", "スクラップ 重量（探索）", "estimated_weight_kg", "actual_weight_kg", 20.0, "%"),
    ]

    lines: list[str] = [
        "# Metal Scanner PoC 残量計測 評価レポート（v2.0）",
        "",
        "> **免責事項**: 本レポートは残量一次推定 PoC の実測比較集計であり、精度保証・取引計量・材料証明ではありません。",
        "",
        "## 1. 全体サマリ（計測不能率・再撮影率・処理時間）",
        "",
        f"- 読み込み計測レコード総数: **{total}**",
        f"- 実測正解確認済み: **{len(confirmed)}** / 未確認（誤差集計除外）: **{len(unconfirmed)}**",
        f"- 計測成功率: **{_fmt_pct(success_rate)}** / 計測不能率 (`unmeasurable`): **{_fmt_pct(unmeasurable_rate)}** ({len(unmeasurable)}件)",
        f"- 再撮影発生率: **{_fmt_pct(retake_rate)}** ({len(retake_records)}件)",
        f"- 画像解析処理時間（中央値 / 95パーセンタイル）: **{_fmt_num(statistics.median(durations) if durations else None, ' ms')}** / **{_fmt_num(percentile(durations, 95.0), ' ms')}**",
        "",
        "## 2. 対象別 誤差評価（計測不能レコードを含めて目標達成率を算出）",
        "",
        "| 測定対象・指標 | 暫定探索目標 | 正解確認件数 | 算出件数 | 計測不能/欠損 | 目標達成率 | 誤差中央値 | 誤差p95 | 最大誤差 |",
        "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]

    for s in summaries:
        target_str = f"≤ {s.target_threshold:g} {s.unit}"
        lines.append(
            f"| {s.metric_label} | {target_str} | {s.total_confirmed_records} | {s.evaluated_count} | "
            f"{s.unmeasurable_or_missing_count} | {_fmt_pct(s.pass_rate_of_confirmed)} | "
            f"{_fmt_num(s.median_error, s.unit)} | {_fmt_num(s.p95_error, s.unit)} | {_fmt_num(s.max_error, s.unit)} |"
        )
    lines.append("")
    return "\n".join(lines)


def write_measurements_csv(records: list[dict[str, Any]], output_path: Path) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    fieldnames = [
        "measurement_id",
        "scan_id",
        "timestamp",
        "shape_type",
        "status",
        "calibration_method",
        "material_class",
        "area_m2",
        "actual_area_m2",
        "area_rel_err_pct",
        "estimated_weight_kg",
        "actual_weight_kg",
        "weight_rel_err_pct",
        "count",
        "actual_count",
        "processing_duration_ms",
        "retake_count",
    ]
    with output_path.open("w", encoding="utf-8", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=fieldnames)
        writer.writeheader()
        for r in records:
            gt = r.get("ground_truth", {})
            area_err = ""
            if r.get("area_m2") is not None and gt.get("actual_area_m2") not in (None, 0):
                err, _ = compute_error_metric(float(r["area_m2"]), float(gt["actual_area_m2"]))
                area_err = f"{err:.3f}"
            weight_err = ""
            if r.get("estimated_weight_kg") is not None and gt.get("actual_weight_kg") not in (None, 0):
                err, _ = compute_error_metric(float(r["estimated_weight_kg"]), float(gt["actual_weight_kg"]))
                weight_err = f"{err:.3f}"
            writer.writerow(
                {
                    "measurement_id": r.get("measurement_id", ""),
                    "scan_id": r.get("scan_id", ""),
                    "timestamp": r.get("timestamp", ""),
                    "shape_type": r.get("shape_type", ""),
                    "status": r.get("status", ""),
                    "calibration_method": r.get("calibration_method", ""),
                    "material_class": r.get("material_class") or "",
                    "area_m2": r.get("area_m2") if r.get("area_m2") is not None else "",
                    "actual_area_m2": gt.get("actual_area_m2") if gt.get("actual_area_m2") is not None else "",
                    "area_rel_err_pct": area_err,
                    "estimated_weight_kg": r.get("estimated_weight_kg") if r.get("estimated_weight_kg") is not None else "",
                    "actual_weight_kg": gt.get("actual_weight_kg") if gt.get("actual_weight_kg") is not None else "",
                    "weight_rel_err_pct": weight_err,
                    "count": r.get("count") if r.get("count") is not None else "",
                    "actual_count": gt.get("actual_count") if gt.get("actual_count") is not None else "",
                    "processing_duration_ms": r.get("processing_duration_ms") if r.get("processing_duration_ms") is not None else "",
                    "retake_count": r.get("retake_count", 0),
                }
            )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate Metal Scanner PoC v2.0 measurement JSON files and generate error evaluation reports."
    )
    parser.add_argument("inputs", nargs="+", type=Path, help="Measurement JSON file(s) or directories.")
    parser.add_argument("--output", "-o", type=Path, default=None, help="Output Markdown report path.")
    parser.add_argument("--csv", type=Path, default=None, help="Optional CSV export path.")
    args = parser.parse_args(argv)

    try:
        records = load_measurements(args.inputs)
    except Exception as exc:  # noqa: BLE001
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    if args.csv is not None:
        write_measurements_csv(records, args.csv)

    report = render_markdown_report(records)
    if args.output is not None:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(report, encoding="utf-8")
        print(f"Measurement report written to {args.output} ({len(records)} records processed).")
    else:
        print(report)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
