from __future__ import annotations

import base64
from typing import Callable

from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.responses import JSONResponse

from .config import GatewayConfig
from .openai_client import MultimodalAIProvider, OpenAIMultimodalProvider, UpstreamAIError
from .schemas import AnalyzeRequest, AnalyzeResponse
from .security import SlidingWindowRateLimiter, verify_bearer_token


def create_app(
    config: GatewayConfig | None = None,
    provider: MultimodalAIProvider | None = None,
) -> FastAPI:
    resolved_config = config or GatewayConfig.from_env()
    resolved_provider = provider or OpenAIMultimodalProvider(resolved_config)
    rate_limiter = SlidingWindowRateLimiter(
        max_requests=resolved_config.rate_limit_requests_per_minute,
        window_seconds=60.0,
    )

    app = FastAPI(
        title="Metal Scanner PoC External AI Gateway",
        version="0.1.0",
        docs_url=None,
        redoc_url=None,
    )

    @app.middleware("http")
    async def enforce_request_size_limit(request: Request, call_next: Callable):
        content_length = request.headers.get("content-length")
        if content_length is not None:
            try:
                if int(content_length) > resolved_config.max_request_bytes:
                    return JSONResponse(
                        status_code=413,
                        content={"detail": "Request payload exceeds maximum allowed size."},
                    )
            except ValueError:
                return JSONResponse(status_code=400, content={"detail": "Invalid Content-Length header."})

        body = await request.body()
        if len(body) > resolved_config.max_request_bytes:
            return JSONResponse(
                status_code=413,
                content={"detail": "Request payload exceeds maximum allowed size."},
            )
        return await call_next(request)

    @app.get("/health")
    async def health() -> dict[str, str]:
        return {
            "status": "ok",
            "model": resolved_config.openai_model,
        }

    @app.post("/v1/analyze", response_model=AnalyzeResponse)
    async def analyze(
        payload: AnalyzeRequest,
        request: Request,
        authorization: str | None = Header(default=None),
    ) -> AnalyzeResponse:
        # Fail closed when gateway auth token is unset (NFR-05: never expose unauthenticated)
        if not resolved_config.gateway_auth_token:
            raise HTTPException(
                status_code=503,
                detail="Gateway authentication is not configured (set GATEWAY_AUTH_TOKEN).",
            )

        if not verify_bearer_token(authorization, resolved_config.gateway_auth_token):
            raise HTTPException(status_code=401, detail="Invalid or missing bearer token.")

        client_host = request.client.host if request.client else "unknown"
        if not rate_limiter.allow(client_host):
            raise HTTPException(status_code=429, detail="Rate limit exceeded. Try again later.")

        # Validate per-image decoded size bounds (NFR-05)
        for field_name, b64_value in (
            ("ambient_roi_jpeg_base64", payload.ambient_roi_jpeg_base64),
            ("flash_roi_jpeg_base64", payload.flash_roi_jpeg_base64),
        ):
            decoded = base64.b64decode(b64_value, validate=True)
            if len(decoded) > resolved_config.max_image_bytes:
                raise HTTPException(
                    status_code=413,
                    detail=f"{field_name} exceeds maximum decoded image size ({resolved_config.max_image_bytes} bytes).",
                )

        try:
            return await resolved_provider.analyze(payload)
        except UpstreamAIError as exc:
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from exc

    return app


app = create_app()
