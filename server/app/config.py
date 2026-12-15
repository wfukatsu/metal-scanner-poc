from __future__ import annotations

import os
from dataclasses import dataclass

DISCLAIMER_TEXT = (
    "本結果は外観・内蔵センサーに基づく一次推定であり、"
    "化学組成分析・材料証明・品質保証には使用できません。"
)


@dataclass(frozen=True)
class GatewayConfig:
    openai_api_key: str
    openai_model: str
    openai_base_url: str
    openai_timeout_seconds: float
    gateway_auth_token: str
    max_request_bytes: int
    max_image_bytes: int
    rate_limit_requests_per_minute: int

    @classmethod
    def from_env(cls) -> "GatewayConfig":
        return cls(
            openai_api_key=os.getenv("OPENAI_API_KEY", "").strip(),
            openai_model=os.getenv("OPENAI_MODEL", "gpt-4.1-mini").strip() or "gpt-4.1-mini",
            openai_base_url=os.getenv("OPENAI_BASE_URL", "https://api.openai.com/v1").strip().rstrip("/"),
            openai_timeout_seconds=float(os.getenv("OPENAI_TIMEOUT_SECONDS", "30")),
            gateway_auth_token=os.getenv("GATEWAY_AUTH_TOKEN", "").strip(),
            max_request_bytes=int(os.getenv("MAX_REQUEST_BYTES", str(4 * 1024 * 1024))),
            max_image_bytes=int(os.getenv("MAX_IMAGE_BYTES", str(1536 * 1024))),
            rate_limit_requests_per_minute=int(os.getenv("RATE_LIMIT_REQUESTS_PER_MINUTE", "30")),
        )
