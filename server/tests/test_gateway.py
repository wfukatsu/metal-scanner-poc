from __future__ import annotations

import base64
import sys
import unittest
from pathlib import Path

SERVER_ROOT = Path(__file__).resolve().parents[1]
if str(SERVER_ROOT) not in sys.path:
    sys.path.insert(0, str(SERVER_ROOT))

from app.security import SlidingWindowRateLimiter, verify_bearer_token  # noqa: E402


class TestSecurityHelpers(unittest.TestCase):
    def test_verify_bearer_token(self) -> None:
        self.assertTrue(verify_bearer_token("Bearer secret-123", "secret-123"))
        self.assertTrue(verify_bearer_token("bearer secret-123", "secret-123"))
        self.assertFalse(verify_bearer_token("Bearer wrong", "secret-123"))
        self.assertFalse(verify_bearer_token("Basic secret-123", "secret-123"))
        self.assertFalse(verify_bearer_token(None, "secret-123"))
        self.assertFalse(verify_bearer_token("Bearer secret-123", ""))

    def test_rate_limiter_enforces_window(self) -> None:
        limiter = SlidingWindowRateLimiter(max_requests=2, window_seconds=60.0)
        self.assertTrue(limiter.allow("10.0.0.1", now=100.0))
        self.assertTrue(limiter.allow("10.0.0.1", now=110.0))
        self.assertFalse(limiter.allow("10.0.0.1", now=120.0))
        # Different client is independent
        self.assertTrue(limiter.allow("10.0.0.2", now=120.0))
        # Window expires
        self.assertTrue(limiter.allow("10.0.0.1", now=161.0))


try:
    from fastapi.testclient import TestClient

    from app.config import GatewayConfig
    from app.main import create_app
    from app.openai_client import UpstreamAIError, parse_openai_chat_completion_payload
    from app.schemas import AnalyzeRequest, AnalyzeResponse, MaterialClass

    FASTAPI_AVAILABLE = True
except ModuleNotFoundError:
    FASTAPI_AVAILABLE = False


def make_valid_request_body() -> dict:
    img_b64 = base64.b64encode(b"\xff\xd8\xff\xe0dummyjpeg").decode("ascii")
    return {
        "schema_version": "1.0.0",
        "scan_id": "scan-001",
        "ambient_roi_jpeg_base64": img_b64,
        "flash_roi_jpeg_base64": img_b64,
        "features": {
            "ambient": {
                "rgb": {"mean_r": 0.72, "mean_g": 0.43, "mean_b": 0.30},
                "mean_saturation": 0.58,
                "mean_luminance": 0.48,
                "clipped_white_ratio": 0.0,
                "pixel_count": 256,
            },
            "flash": {
                "rgb": {"mean_r": 0.85, "mean_g": 0.52, "mean_b": 0.36},
                "mean_saturation": 0.57,
                "mean_luminance": 0.57,
                "clipped_white_ratio": 0.01,
                "pixel_count": 256,
            },
            "flash_delta": {
                "luminance_delta": 0.09,
                "saturation_delta": -0.01,
                "r_delta": 0.13,
                "g_delta": 0.09,
                "b_delta": 0.06,
                "measurement_note": "sRGB/JPEG image delta (not physical reflectance)",
            },
            "magnetic_field": {
                "status": "measured",
                "baseline_micro_tesla": 45.0,
                "specimen_micro_tesla": 45.5,
                "delta_micro_tesla": 0.5,
                "note": None,
            },
        },
        "capture_conditions": {
            "exposure_lock": "locked",
            "white_balance_lock": "locked",
            "focus_lock": "locked",
            "flash_supported": True,
            "flash_fired": True,
            "constraints": [],
        },
    }


@unittest.skipUnless(FASTAPI_AVAILABLE, "fastapi/pydantic/httpx not installed in current python environment")
class TestGatewayAPIAndOpenAIParsing(unittest.TestCase):
    def _make_config(self, **overrides) -> GatewayConfig:
        base = dict(
            openai_api_key="sk-test",
            openai_model="gpt-4.1-mini",
            openai_base_url="https://api.openai.com/v1",
            openai_timeout_seconds=10.0,
            gateway_auth_token="valid-token",
            max_request_bytes=1024 * 1024,
            max_image_bytes=256 * 1024,
            rate_limit_requests_per_minute=5,
        )
        base.update(overrides)
        return GatewayConfig(**base)

    def test_parse_openai_valid_and_refusal_and_invalid(self) -> None:
        valid_payload = {
            "model": "gpt-4.1-mini",
            "choices": [
                {
                    "message": {
                        "content": '{"predicted_class":"copper","rationale":"赤橙色の金属光沢です。","observed_cues":["赤橙色"]}',
                        "refusal": None,
                    }
                }
            ],
        }
        parsed = parse_openai_chat_completion_payload(valid_payload, default_model="gpt-4.1-mini")
        self.assertEqual(parsed.status, "succeeded")
        self.assertEqual(parsed.predicted_class, MaterialClass.copper)

        refusal_payload = {
            "model": "gpt-4.1-mini",
            "choices": [{"message": {"content": None, "refusal": "判定を拒否しました"}}],
        }
        refused = parse_openai_chat_completion_payload(refusal_payload, default_model="gpt-4.1-mini")
        self.assertEqual(refused.status, "refused")
        self.assertEqual(refused.predicted_class, MaterialClass.unknown)

        bad_enum_payload = {
            "model": "gpt-4.1-mini",
            "choices": [{"message": {"content": '{"predicted_class":"platinum","rationale":"x","observed_cues":[]}'}}],
        }
        with self.assertRaises(UpstreamAIError):
            parse_openai_chat_completion_payload(bad_enum_payload, default_model="gpt-4.1-mini")

    def test_analyze_success_auth_rate_limit_and_size_limit(self) -> None:
        class StubProvider:
            async def analyze(self, request: AnalyzeRequest) -> AnalyzeResponse:
                return AnalyzeResponse(
                    status="succeeded",
                    predicted_class=MaterialClass.copper,
                    rationale="赤橙色の外観から銅候補です。",
                    observed_cues=["赤橙色"],
                    model="gpt-4.1-mini",
                )

        app = create_app(config=self._make_config(rate_limit_requests_per_minute=2), provider=StubProvider())
        client = TestClient(app)

        # Health works
        self.assertEqual(client.get("/health").status_code, 200)

        # Missing/wrong token -> 401
        r_unauth = client.post("/v1/analyze", json=make_valid_request_body())
        self.assertEqual(r_unauth.status_code, 401)
        r_wrong = client.post(
            "/v1/analyze",
            json=make_valid_request_body(),
            headers={"Authorization": "Bearer wrong-token"},
        )
        self.assertEqual(r_wrong.status_code, 401)

        # Authorized succeeds up to rate limit
        headers = {"Authorization": "Bearer valid-token"}
        r1 = client.post("/v1/analyze", json=make_valid_request_body(), headers=headers)
        self.assertEqual(r1.status_code, 200)
        self.assertEqual(r1.json()["predicted_class"], "copper")

        r2 = client.post("/v1/analyze", json=make_valid_request_body(), headers=headers)
        self.assertEqual(r2.status_code, 200)

        # 3rd request within window -> 429
        r3 = client.post("/v1/analyze", json=make_valid_request_body(), headers=headers)
        self.assertEqual(r3.status_code, 429)

    def test_fail_closed_when_gateway_token_unset(self) -> None:
        class StubProvider:
            async def analyze(self, request: AnalyzeRequest) -> AnalyzeResponse:
                raise AssertionError("Should never reach provider without GATEWAY_AUTH_TOKEN")

        app = create_app(config=self._make_config(gateway_auth_token=""), provider=StubProvider())
        client = TestClient(app)
        resp = client.post("/v1/analyze", json=make_valid_request_body())
        self.assertEqual(resp.status_code, 503)

    def test_request_size_limit_returns_413(self) -> None:
        class StubProvider:
            async def analyze(self, request: AnalyzeRequest) -> AnalyzeResponse:
                raise AssertionError("Should never reach provider when payload exceeds limit")

        app = create_app(config=self._make_config(max_request_bytes=128), provider=StubProvider())
        client = TestClient(app)
        resp = client.post(
            "/v1/analyze",
            json=make_valid_request_body(),
            headers={"Authorization": "Bearer valid-token"},
        )
        self.assertEqual(resp.status_code, 413)


if __name__ == "__main__":
    unittest.main()
