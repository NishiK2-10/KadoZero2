"""Gemini API クライアント + サーキットブレーカー。

使用制限 (429) や連続失敗を検知すると一定時間 Gemini をスキップし、
呼び出し側は即座にフォールバック (softener) に切り替えられる。
"""

import json
import ssl
import threading
import time
from urllib import error, request

import certifi

GEMINI_MODEL = "gemini-2.5-flash"
_TIMEOUT_SECONDS = 15


class GeminiUnavailable(Exception):
    """Gemini が使えない (quota / 障害 / パース失敗)。フォールバックを使うこと。"""


class _CircuitBreaker:
    def __init__(self, failure_threshold: int = 3, cooldown_seconds: float = 60.0) -> None:
        self._failures = 0
        self._threshold = failure_threshold
        self._cooldown = cooldown_seconds
        self._open_until = 0.0
        self._lock = threading.Lock()

    def is_open(self) -> bool:
        with self._lock:
            return time.monotonic() < self._open_until

    def record_success(self) -> None:
        with self._lock:
            self._failures = 0

    def record_failure(self, quota_exceeded: bool = False) -> None:
        with self._lock:
            self._failures += 1
            if quota_exceeded:
                # 使用制限は長めに休む (5分)
                self._open_until = time.monotonic() + 300
                self._failures = 0
            elif self._failures >= self._threshold:
                self._open_until = time.monotonic() + self._cooldown
                self._failures = 0


breaker = _CircuitBreaker()


def _post(prompt: str, api_key: str, want_json: bool) -> str:
    if breaker.is_open():
        raise GeminiUnavailable("circuit breaker open")

    generation_config: dict = {"temperature": 0.2}
    if want_json:
        generation_config["responseMimeType"] = "application/json"

    req_body = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": generation_config,
        "safetySettings": [
            {"category": "HARM_CATEGORY_HARASSMENT", "threshold": "BLOCK_NONE"},
            {"category": "HARM_CATEGORY_HATE_SPEECH", "threshold": "BLOCK_NONE"},
            {"category": "HARM_CATEGORY_SEXUALLY_EXPLICIT", "threshold": "BLOCK_NONE"},
            {"category": "HARM_CATEGORY_DANGEROUS_CONTENT", "threshold": "BLOCK_NONE"},
        ],
    }
    url = (
        f"https://generativelanguage.googleapis.com/v1beta/models/"
        f"{GEMINI_MODEL}:generateContent"
    )
    http_req = request.Request(
        url,
        data=json.dumps(req_body).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            # API キーは URL ではなくヘッダーで送る (ログ漏えい対策)
            "x-goog-api-key": api_key,
        },
        method="POST",
    )

    try:
        ssl_context = ssl.create_default_context(cafile=certifi.where())
        with request.urlopen(http_req, timeout=_TIMEOUT_SECONDS, context=ssl_context) as resp:
            raw = resp.read().decode("utf-8")
    except error.HTTPError as e:
        quota = e.code == 429
        breaker.record_failure(quota_exceeded=quota)
        raise GeminiUnavailable(f"HTTP {e.code}") from e
    except Exception as e:
        breaker.record_failure()
        raise GeminiUnavailable(str(e)) from e

    try:
        parsed = json.loads(raw)
        text = parsed["candidates"][0]["content"]["parts"][0]["text"]
    except Exception as e:
        breaker.record_failure()
        raise GeminiUnavailable(f"response parse failed: {e}") from e

    breaker.record_success()
    return text


def generate_json(prompt: str, api_key: str) -> dict:
    text = _post(prompt, api_key, want_json=True)
    try:
        return json.loads(text)
    except Exception as e:
        raise GeminiUnavailable(f"json decode failed: {e}") from e


def generate_text(prompt: str, api_key: str) -> str:
    return _post(prompt, api_key, want_json=False).strip()
