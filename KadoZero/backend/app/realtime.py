"""WebSocket 接続管理。

ユーザー単位で複数接続 (複数端末) を保持し、会話メンバーへイベントを
プッシュ配信する。REST ハンドラ (threadpool 上の同期関数) からは
`notify_users_threadsafe` を使ってイベントループへ橋渡しする。
"""

import asyncio
import json
from collections import defaultdict

from fastapi import WebSocket


class ConnectionManager:
    def __init__(self) -> None:
        self._connections: dict[str, set[WebSocket]] = defaultdict(set)
        self._lock = asyncio.Lock()
        self.loop: asyncio.AbstractEventLoop | None = None

    async def connect(self, user_id: str, websocket: WebSocket) -> None:
        async with self._lock:
            self._connections[user_id].add(websocket)

    async def disconnect(self, user_id: str, websocket: WebSocket) -> None:
        async with self._lock:
            self._connections[user_id].discard(websocket)
            if not self._connections[user_id]:
                self._connections.pop(user_id, None)

    def is_online(self, user_id: str) -> bool:
        return user_id in self._connections

    async def send_to_user(self, user_id: str, payload: dict) -> None:
        sockets = list(self._connections.get(user_id, ()))
        if not sockets:
            return
        message = json.dumps(payload, ensure_ascii=False, default=str)
        for ws in sockets:
            try:
                await ws.send_text(message)
            except Exception:
                await self.disconnect(user_id, ws)

    async def send_to_users(self, user_ids: list[str], payloads: dict[str, dict] | dict) -> None:
        """payloads が dict[user_id] なら個別配信、単一 dict なら全員同一配信。"""
        for uid in user_ids:
            payload = payloads.get(uid) if isinstance(payloads, dict) and uid in payloads else payloads
            if isinstance(payload, dict) and not payload.get("type") and isinstance(payloads, dict):
                continue
            await self.send_to_user(uid, payload)  # type: ignore[arg-type]

    def notify_users_threadsafe(self, user_ids: list[str], payload_by_user: dict[str, dict]) -> None:
        """同期コード (REST ハンドラ) からの配信。user_id ごとのペイロードを送る。"""
        if self.loop is None or self.loop.is_closed():
            return
        for uid in user_ids:
            payload = payload_by_user.get(uid)
            if payload is None:
                continue
            asyncio.run_coroutine_threadsafe(self.send_to_user(uid, payload), self.loop)

    def broadcast_threadsafe(self, user_ids: list[str], payload: dict) -> None:
        """同期コードから全員へ同一ペイロードを配信。"""
        self.notify_users_threadsafe(user_ids, {uid: payload for uid in user_ids})


manager = ConnectionManager()
