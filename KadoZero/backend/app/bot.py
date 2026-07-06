"""カドボット — 動作確認用の自動返信ボット。

@kadobot を友だち追加して DM を送ると、人間っぽい間合いで
「入力中... → 既読 → 返信 (時々リアクション)」を返す。
これ1人で 既読 / リアクション / リプライ / リアルタイム配信 の全機能を検証できる。
"""

import random
import threading
import time
import uuid

from sqlalchemy import and_, select
from sqlalchemy.orm import Session

from .db import SessionLocal
from .db_models import Message, MessageReaction, User, utc_now
from .security import hash_password

BOT_HANDLE = "@kadobot"
BOT_EMAIL = "bot@kadozero.internal"
BOT_NAME = "カドボット"


def ensure_bot_user() -> str:
    """起動時にボットユーザーを作成 (存在すればそのまま)。ID を返す。"""
    db: Session = SessionLocal()
    try:
        existing = db.scalar(select(User).where(User.handle == BOT_HANDLE))
        if existing:
            return existing.id
        bot = User(
            id=str(uuid.uuid4()),
            email=BOT_EMAIL,
            handle=BOT_HANDLE,
            display_name=BOT_NAME,
            # ログイン不可能なランダムパスワード
            password_hash=hash_password(uuid.uuid4().hex + uuid.uuid4().hex),
            status_message="動作確認用ボットです。何か送ってみてください",
        )
        db.add(bot)
        db.commit()
        return bot.id
    finally:
        db.close()


_HELP_TEXT = (
    "カドボットの使い方 🤖\n"
    "・何か送る → 自動で返信します (既読・入力中表示のテスト)\n"
    "・「リプライ」を含めて送る → あなたのメッセージにリプライで返します\n"
    "・「リアクション」を含めて送る → あなたのメッセージに ❤️ を付けます\n"
    "・「エコー ○○」→ ○○ をそのまま返します\n"
    "・乱暴な言葉を送ってみると、やわらか変換の効果も確認できます"
)

_DEFAULT_REPLIES = [
    "メッセージ届いています！リアルタイム配信も正常です ⚡",
    "受信OKです。左上に「既読」が付いていれば既読機能も動いています",
    "こんにちは！今日も角の立たない一日を 🌸",
    "ちゃんと聞いていますよ。「ヘルプ」と送ると私にできることを紹介します",
    "その調子です。バブルを長押しするとリアクションやリプライも試せます",
]


def _build_reply(text: str) -> tuple[str, bool, bool]:
    """(返信本文, リプライ形式にするか, ハートを付けるか)"""
    lowered = text.lower()

    if "ヘルプ" in text or "help" in lowered or "使い方" in text:
        return _HELP_TEXT, False, False
    if text.startswith("エコー"):
        echoed = text[len("エコー"):].strip() or "(空っぽでした)"
        return echoed, False, False
    if "リプライ" in text or "返信" in text:
        return "こういうふうにリプライで返せます 👆", True, False
    if "リアクション" in text:
        return "あなたのメッセージに ❤️ を付けました。バブルの下を見てください", False, True
    if "ありがとう" in text or "すごい" in text:
        return "どういたしまして！そう言ってもらえると嬉しいです 😊", False, True
    if "既読" in text:
        return "私がこのメッセージを読んだ瞬間、あなたの画面に「既読」が付いたはずです", False, False
    return random.choice(_DEFAULT_REPLIES), False, False


def schedule_bot_reply(
    bot_user_id: str,
    conversation_id: str,
    user_message_id: str,
    user_text: str,
    kind: str = "text",
) -> None:
    """ユーザーのメッセージに対する自動返信をバックグラウンドで実行。"""

    def worker() -> None:
        # 循環 import 回避のため遅延 import
        from .main import _broadcast_message, _broadcast_reactions, _mark_read
        from .realtime import manager

        db: Session = SessionLocal()
        try:
            member_ids_stmt = select(Message.sender_id).where(Message.id == user_message_id)
            sender_id = db.scalar(member_ids_stmt)
            if not sender_id:
                return

            # 1. すぐ「入力中...」を見せる
            manager.broadcast_threadsafe(
                [sender_id],
                {
                    "type": "typing",
                    "conversation_id": conversation_id,
                    "user_id": bot_user_id,
                    "is_typing": True,
                },
            )

            # 2. 少し置いて既読 (人間っぽい間合い)
            time.sleep(0.8)
            try:
                _mark_read(db, conversation_id, bot_user_id, None)
            except Exception:
                pass

            if kind == "sticker":
                reply_text, as_reply, with_heart = (
                    "スタンプ届きました！いいセンスですね 🎉", False, True
                )
            else:
                reply_text, as_reply, with_heart = _build_reply(user_text)

            # 3. リアクション
            if with_heart:
                target = db.get(Message, user_message_id)
                if target and target.deleted_at is None:
                    existing = db.get(
                        MessageReaction, {"message_id": user_message_id, "user_id": bot_user_id}
                    )
                    if not existing:
                        db.add(
                            MessageReaction(
                                message_id=user_message_id, user_id=bot_user_id, emoji="❤️"
                            )
                        )
                        db.commit()
                    _broadcast_reactions(db, target)

            # 4. 返信本文
            time.sleep(0.9)
            manager.broadcast_threadsafe(
                [sender_id],
                {
                    "type": "typing",
                    "conversation_id": conversation_id,
                    "user_id": bot_user_id,
                    "is_typing": False,
                },
            )

            row = Message(
                id=str(uuid.uuid4()),
                conversation_id=conversation_id,
                sender_id=bot_user_id,
                client_message_id=str(uuid.uuid4()),
                body=reply_text,
                original_body=None,
                kind="text",
                reply_to_id=user_message_id if as_reply else None,
            )
            db.add(row)

            from .db_models import Conversation, ConversationMember

            conv = db.get(Conversation, conversation_id)
            if conv:
                conv.last_message_at = utc_now()
            bot_member = db.scalar(
                select(ConversationMember).where(
                    and_(
                        ConversationMember.conversation_id == conversation_id,
                        ConversationMember.user_id == bot_user_id,
                    )
                )
            )
            if bot_member:
                bot_member.last_read_at = utc_now()
            db.commit()
            db.refresh(row)
            _broadcast_message(db, row, bot_user_id)
        except Exception:
            # ボットの失敗は本体機能に影響させない
            pass
        finally:
            db.close()

    threading.Thread(target=worker, daemon=True).start()
