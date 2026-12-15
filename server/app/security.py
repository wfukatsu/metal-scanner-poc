from __future__ import annotations

import hmac
import time
from collections import defaultdict, deque
from threading import Lock


def verify_bearer_token(authorization_header: str | None, expected_token: str) -> bool:
    """Constant-time bearer token check (NFR-04, NFR-05)."""
    if not expected_token:
        return False
    if not authorization_header:
        return False
    parts = authorization_header.split(" ", 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return False
    provided = parts[1].strip()
    if not provided:
        return False
    return hmac.compare_digest(provided.encode("utf-8"), expected_token.encode("utf-8"))


class SlidingWindowRateLimiter:
    """Simple in-memory per-client sliding window rate limiter (NFR-05)."""

    def __init__(self, max_requests: int, window_seconds: float = 60.0) -> None:
        self.max_requests = max_requests
        self.window_seconds = window_seconds
        self._hits: dict[str, deque[float]] = defaultdict(deque)
        self._lock = Lock()

    def allow(self, client_key: str, now: float | None = None) -> bool:
        if self.max_requests <= 0:
            return True
        current = time.monotonic() if now is None else now
        cutoff = current - self.window_seconds
        with self._lock:
            bucket = self._hits[client_key]
            while bucket and bucket[0] <= cutoff:
                bucket.popleft()
            if len(bucket) >= self.max_requests:
                return False
            bucket.append(current)
            return True
