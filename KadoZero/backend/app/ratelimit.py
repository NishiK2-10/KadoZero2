"""シンプルなインメモリ・スライディングウィンドウ式レートリミッタ。

単一プロセス運用 (Render Web Service 1台) を前提とした軽量実装。
外部依存なし・スレッドセーフ。
"""

import threading
import time
from collections import defaultdict, deque

from fastapi import HTTPException


class RateLimiter:
    def __init__(self) -> None:
        self._hits: dict[str, deque[float]] = defaultdict(deque)
        self._lock = threading.Lock()

    def check(self, key: str, limit: int, window_seconds: float) -> None:
        """制限超過なら HTTP 429 を送出する。"""
        now = time.monotonic()
        with self._lock:
            q = self._hits[key]
            cutoff = now - window_seconds
            while q and q[0] < cutoff:
                q.popleft()
            if len(q) >= limit:
                retry_after = max(1, int(q[0] + window_seconds - now) + 1)
                raise HTTPException(
                    status_code=429,
                    detail="too many requests",
                    headers={"Retry-After": str(retry_after)},
                )
            q.append(now)
            # メモリ肥大防止
            if len(self._hits) > 50_000:
                stale = [k for k, v in self._hits.items() if not v or v[-1] < cutoff]
                for k in stale:
                    del self._hits[k]


limiter = RateLimiter()
