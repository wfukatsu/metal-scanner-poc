from __future__ import annotations

import base64
import json
import math
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parents[1]
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import calibrate_and_analyze_raw as raw_cal  # noqa: E402
import evaluate_scans  # noqa: E402


def _make_scored_scan(
    scan_id: str,
    gt_class: str,
    coreml_pred: str,
    scores: dict[str, float],
    specimen_id: str,
    lighting_env_id: str,
    captured_bayer_raw: bool = True,
) -> dict:
    b64 = base64.b64encode(b"\xff\xd8\xff\xe0test").decode("ascii")
    return {
        "schema_version": "2.0.0",
        "scan_id": scan_id,
        "timestamp": "2026-12-16T12:00:00Z",
        "mode": "identify",
        "images": {
            "ambient_roi_jpeg_base64": b64,
            "flash_roi_jpeg_base64": b64,
            "image_format": "jpeg",
            "width": 64,
            "height": 64,
        },
        "capture_conditions": {
            "exposure_lock": "locked",
            "white_balance_lock": "locked",
            "focus_lock": "locked",
            "flash_supported": True,
            "flash_fired": True,
            "constraints": [],
            "illumination_mode": "torch_pulse",
            "captured_bayer_raw": captured_bayer_raw,
        },
        "features": {
            "ambient": {},
            "flash": {},
            "flash_delta": {},
            "magnetic_field": {"status": "not_measured", "delta_micro_tesla": None},
        },
        "local_result": {
            "status": "succeeded",
            "predicted_class": "unknown" if gt_class in evaluate_scans.SILVER_METALS else gt_class,
            "inference_duration_ms": 0.3,
        },
        "coreml_result": {
            "status": "predicted",
            "predicted_class": coreml_pred,
            "class_scores": scores,
            "inference_duration_ms": 12.5,
        },
        "ai_result": {"status": "not_requested", "predicted_class": None},
        "ground_truth": {"status": "confirmed", "material_class": gt_class},
        "provenance": {
            "specimen_id": specimen_id,
            "lighting_env_id": lighting_env_id,
            "calibration_id": "cal-001",
        },
    }


class TestRawCalibrationAndSelectiveEval(unittest.TestCase):
    def test_ciede2000_sharma_benchmark(self) -> None:
        d_e = raw_cal.delta_e_2000((50.0, 2.6772, -79.7751), (50.0, 0.0, -82.7485))
        self.assertAlmostEqual(d_e, 2.0425, places=3)

    def test_finlayson_rpcc_beats_linear_and_is_scale_invariant(self) -> None:
        refs = raw_cal.reference_patches_d65()
        measured = []
        for _, xyz, _ in refs:
            r0, g0, b0 = raw_cal.xyz_d65_to_linear_srgb(xyz)
            r0, g0, b0 = max(0.001, r0), max(0.001, g0), max(0.001, b0)
            cam_r = 0.85 * r0 + 0.14 * g0 + 0.03 * b0 + 0.18 * math.sqrt(r0 * g0) - 0.06 * math.sqrt(r0 * b0)
            cam_g = 0.06 * r0 + 0.88 * g0 + 0.05 * b0 + 0.14 * math.sqrt(g0 * b0) - 0.05 * math.sqrt(r0 * g0)
            cam_b = 0.02 * r0 + 0.08 * g0 + 0.72 * b0 + 0.15 * math.sqrt(r0 * b0) - 0.04 * math.sqrt(g0 * b0)
            measured.append([max(0.001, cam_r), max(0.001, cam_g), max(0.001, cam_b)])

        prof_rpcc = raw_cal.calibrate_colorchecker(measured, model_type="rpcc_degree_2", ridge_lambda=1e-6)
        prof_lin = raw_cal.calibrate_colorchecker(measured, model_type="linear_3x3", ridge_lambda=1e-6)

        self.assertLess(prof_rpcc.loo_mean_delta_e00, 1.0)
        self.assertLess(prof_rpcc.loo_mean_delta_e00, prof_lin.loo_mean_delta_e00)
        self.assertGreater(prof_rpcc.gray_linearity_r2, 0.999)

        # Exposure-scale invariance: T(k * c) == k * T(c)
        k = 1.85
        xyz_base = raw_cal.apply_ccm(prof_rpcc.matrix_rows, [0.40, 0.25, 0.12], "rpcc_degree_2")
        xyz_scaled = raw_cal.apply_ccm(prof_rpcc.matrix_rows, [0.40 * k, 0.25 * k, 0.12 * k], "rpcc_degree_2")
        for a, b in zip(xyz_base, xyz_scaled):
            self.assertAlmostEqual(a * k, b, places=8)

        # Cross-environment illumination repeatability benchmark
        env_sets = {
            "darkroom": measured,
            "factory_led": [[c[0] * 1.01, c[1] * 1.00, c[2] * 0.99] for c in measured],
            "daylight": [[c[0] * 0.99, c[1] * 1.00, c[2] * 1.01] for c in measured],
        }
        rep = raw_cal.evaluate_illumination_repeatability(env_sets, prof_rpcc)
        self.assertLess(rep["mean_cross_env_delta_e00"], 1.5)

    def test_selective_metrics_loso_loeo_and_ablation(self) -> None:
        exp_raw = [
            _make_scored_scan("s1", "aluminum", "aluminum", {"aluminum": 0.92, "stainless": 0.05, "titanium": 0.03}, "SP-AL-1", "env_A"),
            _make_scored_scan("s2", "stainless", "stainless", {"stainless": 0.88, "aluminum": 0.08, "carbon_steel": 0.04}, "SP-SUS-1", "env_A"),
            _make_scored_scan("s3", "titanium", "titanium", {"titanium": 0.84, "stainless": 0.12, "carbon_steel": 0.04}, "SP-TI-1", "env_B"),
            _make_scored_scan("s4", "carbon_steel", "unknown", {"stainless": 0.45, "carbon_steel": 0.40, "titanium": 0.15}, "SP-CS-1", "env_B"),
        ]
        exp_srgb = [
            _make_scored_scan("b1", "aluminum", "stainless", {"stainless": 0.78, "aluminum": 0.18, "titanium": 0.04}, "SP-AL-1", "env_A", captured_bayer_raw=False),
            _make_scored_scan("b2", "stainless", "stainless", {"stainless": 0.75, "aluminum": 0.20, "carbon_steel": 0.05}, "SP-SUS-1", "env_A", captured_bayer_raw=False),
            _make_scored_scan("b3", "titanium", "carbon_steel", {"carbon_steel": 0.72, "titanium": 0.20, "stainless": 0.08}, "SP-TI-1", "env_B", captured_bayer_raw=False),
            _make_scored_scan("b4", "carbon_steel", "stainless", {"stainless": 0.70, "carbon_steel": 0.25, "titanium": 0.05}, "SP-CS-1", "env_B", captured_bayer_raw=False),
        ]

        sel_raw = evaluate_scans.compute_selective_metrics(exp_raw, "coreml")
        sel_srgb = evaluate_scans.compute_selective_metrics(exp_srgb, "coreml")
        self.assertIsNotNone(sel_raw.aurc)
        self.assertIsNotNone(sel_srgb.aurc)
        # RAW experiment ranks all 3 correct predictions above the single hard sample => much lower AURC
        self.assertLess(sel_raw.aurc or 1.0, sel_srgb.aurc or 0.0)
        self.assertGreaterEqual(sel_raw.coverage_at_risk_05 or 0.0, 0.75)

        loso = evaluate_scans.evaluate_by_group(exp_raw, "coreml", "specimen_id")
        loeo = evaluate_scans.evaluate_by_group(exp_raw, "coreml", "lighting_env_id")
        self.assertEqual(loso.group_count, 4)
        self.assertEqual(loeo.group_count, 2)
        self.assertAlmostEqual(loso.macro_group_accuracy or 0.0, 0.75)

        report = evaluate_scans.render_markdown_report(exp_raw)
        self.assertIn("銀色金属 4 クラス部分混同行列", report)
        self.assertIn("AURC", report)
        self.assertIn("LOSO", report)
        self.assertIn("LOEO", report)

        # CLI --ablation comparison check
        with tempfile.TemporaryDirectory() as tmp:
            tdir = Path(tmp)
            p0 = tdir / "exp0.json"
            p1 = tdir / "exp1.json"
            out_md = tdir / "ablation.md"
            p0.write_text(json.dumps(exp_srgb), encoding="utf-8")
            p1.write_text(json.dumps(exp_raw), encoding="utf-8")
            rc = evaluate_scans.main(
                [
                    "--ablation", f"Exp0_sRGB={p0}",
                    "--ablation", f"Exp5_RAW_Lab_BRDF={p1}",
                    "--output", str(out_md),
                ]
            )
            self.assertEqual(rc, 0)
            ab_text = out_md.read_text(encoding="utf-8")
            self.assertIn("Exp0_sRGB", ab_text)
            self.assertIn("Exp5_RAW_Lab_BRDF", ab_text)

    def test_direct_bayer_dng_roundtrip_and_cli_colorchecker_calibration(self) -> None:
        # Build a synthetic 4x6 ColorChecker uncompressed 16-bit RGGB Bayer DNG (48x32 raw -> 24x16 superpixels)
        refs = raw_cal.reference_patches_d65()
        w, h = 48, 32  # 6 cols * 8 raw px, 4 rows * 8 raw px
        bl = 512.0
        wl = 16383.0
        span = wl - bl
        samples = [0] * (w * h)

        for row in range(4):
            for col in range(6):
                patch_idx = row * 6 + col
                _, xyz, _ = refs[patch_idx]
                r0, g0, b0 = raw_cal.xyz_d65_to_linear_srgb(xyz)
                r0, g0, b0 = max(0.005, min(0.95, r0)), max(0.005, min(0.95, g0)), max(0.005, min(0.95, b0))
                rq = int(round(bl + r0 * span))
                gq = int(round(bl + g0 * span))
                bq = int(round(bl + b0 * span))
                for py in range(row * 8, (row + 1) * 8, 2):
                    for px in range(col * 8, (col + 1) * 8, 2):
                        samples[py * w + px] = rq
                        samples[py * w + px + 1] = gq
                        samples[(py + 1) * w + px] = gq
                        samples[(py + 1) * w + px + 1] = bq

        img = raw_cal.BayerDNGImage(
            width=w,
            height=h,
            pattern="rggb",
            samples=samples,
            black_level=(bl, bl, bl, bl),
            white_level=wl,
        )
        dng_bytes = raw_cal.encode_uncompressed_bayer_dng(img)
        parsed = raw_cal.read_bayer_dng_bytes(dng_bytes)
        self.assertEqual(parsed.width, w)
        self.assertEqual(parsed.height, h)
        self.assertEqual(parsed.pattern, "rggb")
        self.assertEqual(parsed.samples, samples)

        with tempfile.TemporaryDirectory() as tmp:
            tdir = Path(tmp)
            dng_path = tdir / "chart.dng"
            out_json = tdir / "profile.json"
            dng_path.write_bytes(dng_bytes)
            rc = raw_cal.main([str(dng_path), "--output", str(out_json)])
            self.assertEqual(rc, 0)
            prof = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertEqual(prof["model_type"], "rpcc_degree_2")
            self.assertLess(prof["loo_mean_delta_e00"], 0.5)
            self.assertGreater(prof["gray_linearity_r2"], 0.999)


if __name__ == "__main__":
    unittest.main()
