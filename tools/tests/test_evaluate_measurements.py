from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import evaluate_measurements  # noqa: E402
import evaluate_scans  # noqa: E402


def _make_plate_record(
    measurement_id: str,
    status: str = "estimated",
    area_m2: float | None = 2.05,
    est_weight: float | None = 160.925,
    actual_area: float | None = 2.04,
    actual_weight: float | None = 160.1,
    confirmed: bool = True,
    processing_ms: float = 42.5,
    retake_count: int = 0,
) -> dict:
    return {
        "measurement_id": measurement_id,
        "scan_id": f"scan-{measurement_id}",
        "schema_version": "2.0.0",
        "timestamp": "2026-12-16T04:00:00Z",
        "mode": "measure",
        "shape_type": "steel_plate",
        "status": status,
        "calibration_method": "reference_square_marker" if status != "unmeasurable" else "uncalibrated",
        "area_m2": area_m2,
        "estimated_weight_kg": est_weight,
        "processing_duration_ms": processing_ms,
        "retake_count": retake_count,
        "ground_truth": {
            "confirmation_status": "confirmed" if confirmed else "unconfirmed",
            "actual_area_m2": actual_area if confirmed else None,
            "actual_weight_kg": actual_weight if confirmed else None,
        },
    }


class TestEvaluateMeasurements(unittest.TestCase):
    def test_at14_computes_relative_error_unmeasurable_rate_and_csv(self) -> None:
        records = [
            # 1. Accurate plate: area err = |2.05-2.04|/2.04 = 0.49%, weight err = |160.925-160.1|/160.1 = 0.515%
            _make_plate_record("m1", area_m2=2.05, est_weight=160.925, actual_area=2.04, actual_weight=160.1, processing_ms=40.0),
            # 2. Larger error plate: area err = 5% (fails <=2%), weight err = 2.5% (passes <=3%)
            _make_plate_record("m2", area_m2=1.05, est_weight=82.0, actual_area=1.00, actual_weight=80.0, processing_ms=80.0, retake_count=1),
            # 3. Unmeasurable confirmed record MUST NOT be silently excluded from pass rate
            _make_plate_record("m3", status="unmeasurable", area_m2=None, est_weight=None, actual_area=1.50, actual_weight=117.0, processing_ms=30.0),
            # 4. Unconfirmed ground truth excluded from accuracy denominator
            _make_plate_record("m4", confirmed=False, processing_ms=50.0),
        ]

        area_summary = evaluate_measurements.evaluate_metric(
            records, "steel_plate", "平置き鋼板 残存面積", "area_m2", "actual_area_m2", 2.0, "%"
        )
        self.assertEqual(area_summary.total_confirmed_records, 3)
        self.assertEqual(area_summary.evaluated_count, 2)
        self.assertEqual(area_summary.unmeasurable_or_missing_count, 1)
        self.assertEqual(area_summary.pass_count, 1)
        self.assertAlmostEqual(area_summary.pass_rate_of_confirmed or 0.0, 1.0 / 3.0, places=4)

        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            json_path = tmp / "batch.json"
            json_path.write_text(json.dumps(records), encoding="utf-8")
            md_path = tmp / "report.md"
            csv_path = tmp / "summary.csv"

            exit_code = evaluate_measurements.main([str(json_path), "--output", str(md_path), "--csv", str(csv_path)])
            self.assertEqual(exit_code, 0)
            md_text = md_path.read_text(encoding="utf-8")
            self.assertIn("計測不能率", md_text)
            self.assertIn("25.0%", md_text)  # 1/4 unmeasurable
            self.assertIn("平置き鋼板 残存面積", md_text)
            csv_text = csv_path.read_text(encoding="utf-8")
            self.assertIn("measurement_id,scan_id", csv_text)
            self.assertIn("m1,scan-m1", csv_text)

    def test_validation_rejects_invalid_schema_and_zero_actual_uses_abs_error(self) -> None:
        bad = _make_plate_record("bad")
        bad["schema_version"] = "1.0.0"
        with self.assertRaises(evaluate_measurements.MeasurementValidationError):
            evaluate_measurements.validate_measurement_record(bad)

        err, is_rel = evaluate_measurements.compute_error_metric(1.5, 0.0)
        self.assertFalse(is_rel)
        self.assertAlmostEqual(err, 1.5)

    def test_evaluate_scans_supports_v2_schema_and_csv(self) -> None:
        import base64

        dummy_b64 = base64.b64encode(b"\xff\xd8\xff\xe0test").decode("ascii")
        rec = {
            "schema_version": "2.0.0",
            "scan_id": "scan-v2-001",
            "timestamp": "2026-12-16T04:00:00Z",
            "mode": "identify",
            "images": {
                "ambient_roi_jpeg_base64": dummy_b64,
                "flash_roi_jpeg_base64": dummy_b64,
            },
            "features": {
                "ambient": {},
                "flash": {},
                "flash_delta": {},
                "magnetic_field": {"delta_micro_tesla": None},
            },
            "local_result": {"status": "succeeded", "predicted_class": "copper", "inference_duration_ms": 0.4},
            "ai_result": {"status": "not_requested", "predicted_class": None},
            "ground_truth": {"status": "confirmed", "material_class": "copper"},
        }
        evaluate_scans.validate_scan_record(rec)
        with tempfile.TemporaryDirectory() as tmpdir:
            csv_out = Path(tmpdir) / "scans.csv"
            evaluate_scans.write_scans_csv([rec], csv_out)
            text = csv_out.read_text(encoding="utf-8")
            self.assertIn("scan-v2-001", text)
            self.assertIn("copper", text)


if __name__ == "__main__":
    unittest.main()
