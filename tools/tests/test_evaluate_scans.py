from __future__ import annotations

import base64
import json
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parents[1]
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import evaluate_scans  # noqa: E402


def make_scan(
    scan_id: str,
    gt_status: str,
    gt_class: str | None,
    local_pred: str,
    ai_status: str = "succeeded",
    ai_pred: str | None = None,
    specimen_id: str | None = None,
) -> dict:
    b64 = base64.b64encode(b"\xff\xd8\xff\xe0test").decode("ascii")
    return {
        "schema_version": "1.0.0",
        "scan_id": scan_id,
        "timestamp": "2026-12-15T09:00:00Z",
        "images": {
            "ambient_roi_jpeg_base64": b64,
            "flash_roi_jpeg_base64": b64,
            "image_format": "jpeg",
            "width": 64,
            "height": 64,
            "roi_normalized": {"x": 0.325, "y": 0.325, "width": 0.35, "height": 0.35},
        },
        "capture_conditions": {
            "exposure_lock": "locked",
            "white_balance_lock": "locked",
            "focus_lock": "locked",
            "flash_supported": True,
            "flash_fired": True,
            "constraints": [],
        },
        "features": {
            "ambient": {
                "rgb": {"mean_r": 0.5, "mean_g": 0.5, "mean_b": 0.5},
                "mean_saturation": 0.1,
                "mean_luminance": 0.5,
                "clipped_white_ratio": 0.0,
                "pixel_count": 64,
            },
            "flash": {
                "rgb": {"mean_r": 0.6, "mean_g": 0.6, "mean_b": 0.6},
                "mean_saturation": 0.1,
                "mean_luminance": 0.6,
                "clipped_white_ratio": 0.0,
                "pixel_count": 64,
            },
            "flash_delta": {
                "luminance_delta": 0.1,
                "saturation_delta": 0.0,
                "r_delta": 0.1,
                "g_delta": 0.1,
                "b_delta": 0.1,
                "measurement_note": "sRGB/JPEG image delta",
            },
            "magnetic_field": {
                "status": "not_measured",
                "baseline_micro_tesla": None,
                "specimen_micro_tesla": None,
                "delta_micro_tesla": None,
                "note": None,
            },
        },
        "local_result": {
            "status": "succeeded",
            "predicted_class": local_pred,
            "candidate_classes": [local_pred] if local_pred != "unknown" else [],
            "rationale": ["test"],
            "method": "rule_based_appearance_v1",
            "algorithm_version": "1.0.0",
            "inference_duration_ms": 0.42,
            "disclaimer": "test disclaimer",
            "error_message": None,
        },
        "ai_result": {
            "status": ai_status,
            "predicted_class": ai_pred,
            "rationale": "ai test" if ai_status == "succeeded" else None,
            "observed_cues": [],
            "model": "gpt-4.1-mini" if ai_status in {"succeeded", "refused"} else None,
            "response_duration_ms": 950.0 if ai_status in {"succeeded", "refused"} else None,
            "disclaimer": "test disclaimer",
            "error_code": None,
            "error_message": None,
        },
        "comparison": {
            "status": "matched" if (ai_status == "succeeded" and local_pred == ai_pred) else "mismatched",
            "local_predicted_class": local_pred,
            "ai_predicted_class": ai_pred,
            "summary_text": "test",
        },
        "ground_truth": {
            "status": gt_status,
            "material_class": gt_class,
            "note": None,
            "updated_at": "2026-12-15T09:01:00Z" if gt_status == "confirmed" else None,
        },
        "provenance": {"specimen_id": specimen_id} if specimen_id else None,
        "disclaimer": "test disclaimer",
    }


class TestEvaluateScans(unittest.TestCase):
    def test_at08_validation_rejects_broken_records(self) -> None:
        bad = make_scan("s1", "confirmed", "unknown", "copper")
        with self.assertRaises(evaluate_scans.ScanValidationError):
            evaluate_scans.validate_scan_record(bad)

        bad_b64 = make_scan("s2", "confirmed", "copper", "copper")
        bad_b64["images"]["ambient_roi_jpeg_base64"] = "!!!not-base64!!!"
        with self.assertRaises(evaluate_scans.ScanValidationError):
            evaluate_scans.validate_scan_record(bad_b64)

    def test_at10_separates_unconfirmed_and_computes_metrics_and_report(self) -> None:
        scans = [
            make_scan("s1", "confirmed", "copper", "copper", "succeeded", "copper", specimen_id="CU-1"),
            make_scan("s2", "confirmed", "brass", "brass", "succeeded", "brass", specimen_id="BR-1"),
            make_scan("s3", "confirmed", "stainless", "unknown", "succeeded", "stainless", specimen_id="SUS-1"),
            make_scan("s4", "confirmed", "non_metal", "unknown", "refused", "unknown", specimen_id="NM-1"),
            # Unconfirmed scan MUST be excluded from accuracy denominators (Req 9.1)
            make_scan("s5", "unconfirmed", None, "unknown", "not_requested", None, specimen_id="UNK-1"),
        ]

        local_eval = evaluate_scans.evaluate_method(scans, "local")
        self.assertEqual(local_eval.total_confirmed, 4)
        self.assertEqual(local_eval.evaluated_count, 4)
        self.assertEqual(local_eval.unknown_count, 2)
        self.assertAlmostEqual(local_eval.coverage or 0.0, 0.5)
        self.assertAlmostEqual(local_eval.unknown_rate or 0.0, 0.5)
        # Overall: 2/4 = 0.5, Predicted-only: 2/2 = 1.0
        self.assertAlmostEqual(local_eval.all_7_classes_overall_accuracy or 0.0, 0.5)
        self.assertAlmostEqual(local_eval.predicted_only_accuracy or 0.0, 1.0)
        # Major 6 metals: copper, brass, stainless -> 2/3 correct
        self.assertAlmostEqual(local_eval.major_6_metals_overall_accuracy or 0.0, 2.0 / 3.0)

        ai_eval = evaluate_scans.evaluate_method(scans, "external_ai")
        self.assertEqual(ai_eval.evaluated_count, 4)
        self.assertEqual(ai_eval.unknown_count, 1)  # refused maps to unknown
        self.assertAlmostEqual(ai_eval.major_6_metals_overall_accuracy or 0.0, 1.0)
        self.assertAlmostEqual(ai_eval.predicted_only_accuracy or 0.0, 1.0)

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            for idx, rec in enumerate(scans):
                (tmp_dir / f"scan_{idx}.json").write_text(json.dumps(rec), encoding="utf-8")
            report_path = tmp_dir / "report.md"
            rc = evaluate_scans.main([str(tmp_dir), "--output", str(report_path)])
            self.assertEqual(rc, 0)
            report = report_path.read_text(encoding="utf-8")
            self.assertIn("Metal Scanner PoC 評価レポート", report)
            self.assertIn("正解確認済み（精度集計対象）: **4**", report)
            self.assertIn("正解未確認（精度集計から除外）: **1**", report)
            self.assertIn("混同行列", report)


if __name__ == "__main__":
    unittest.main()
