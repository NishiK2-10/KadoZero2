import asyncio
import base64
import binascii
import os
import re
import uuid
from contextlib import asynccontextmanager
from datetime import datetime, timedelta

import jwt
from dotenv import load_dotenv
from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request, Response, WebSocket, WebSocketDisconnect
from sqlalchemy import and_, func, or_, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from . import bot, gemini, softener
from .db import Base, SessionLocal, engine
from .db_models import (
    Conversation,
    ConversationMember,
    Friendship,
    Message,
    MessageReaction,
    RefreshToken,
    Sticker,
    User,
    utc_now,
)
from .ratelimit import limiter
from .realtime import manager
from .schemas import (
    AnalyzeRequest,
    AnalyzeResponse,
    AuthResponse,
    ConversationCreateRequest,
    ConversationSummaryResponse,
    FriendAddRequest,
    FriendSummaryResponse,
    LoginRequest,
    LogoutRequest,
    MeResponse,
    MessageCreateRequest,
    MessagePage,
    MessageResponse,
    MeUpdateRequest,
    PartnerInfo,
    ReactionGroup,
    ReactionRequest,
    ReadRequest,
    RefreshRequest,
    ReplyPreview,
    SearchResult,
    SignupRequest,
    StickerMeta,
    StickerUploadRequest,
)
from .security import (
    create_access_token,
    create_refresh_token,
    decode_access_token,
    hash_password,
    hash_refresh_token,
    verify_password,
)

load_dotenv()

UNSEND_WINDOW_HOURS = 24


def _aware(dt: datetime | None) -> datetime | None:
    """SQLite は naive を返すため UTC として補正する (PostgreSQL では aware のまま)。"""
    if dt is None:
        return None
    from datetime import timezone

    return dt.replace(tzinfo=timezone.utc) if dt.tzinfo is None else dt


@asynccontextmanager
async def lifespan(app: FastAPI):
    Base.metadata.create_all(bind=engine)
    if not os.getenv("JWT_SECRET"):
        raise RuntimeError("JWT_SECRET is required in environment")
    manager.loop = asyncio.get_running_loop()
    app.state.bot_user_id = bot.ensure_bot_user()
    yield


app = FastAPI(title="KadoZero API", version="1.0.0", lifespan=lifespan)


# ---------- 共通依存 ----------


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def _client_ip(request: Request) -> str:
    forwarded = request.headers.get("x-forwarded-for")
    if forwarded:
        return forwarded.split(",")[0].strip()
    return request.client.host if request.client else "unknown"


def _extract_bearer_token(auth_header: str | None) -> str:
    if not auth_header:
        raise HTTPException(status_code=401, detail="Authorization header is missing")
    prefix = "Bearer "
    if not auth_header.startswith(prefix):
        raise HTTPException(status_code=401, detail="Invalid authorization scheme")
    token = auth_header[len(prefix):].strip()
    if not token:
        raise HTTPException(status_code=401, detail="Access token is missing")
    return token


def _user_from_token(token: str, db: Session) -> User:
    try:
        payload = decode_access_token(token)
    except jwt.InvalidTokenError:
        raise HTTPException(status_code=401, detail="invalid access token")
    if payload.get("type") != "access":
        raise HTTPException(status_code=401, detail="invalid token type")
    user_id = str(payload.get("sub", ""))
    if not user_id:
        raise HTTPException(status_code=401, detail="invalid token subject")
    user = db.get(User, user_id)
    if not user or user.deleted_at is not None:
        raise HTTPException(status_code=401, detail="user not found")
    return user


def current_user(
    authorization: str | None = Header(default=None),
    db: Session = Depends(get_db),
) -> User:
    return _user_from_token(_extract_bearer_token(authorization), db)


@app.get("/health")
def health() -> dict[str, str]:
    return {"status": "ok"}


# ---------- Auth ----------


def _normalize_email(email: str) -> str:
    return email.strip().lower()


def _normalize_handle(handle: str) -> str:
    trimmed = handle.strip()
    if not trimmed.startswith("@"):
        trimmed = f"@{trimmed}"
    return trimmed


def _validate_password_strength(password: str) -> None:
    if len(password) < 10:
        raise HTTPException(status_code=400, detail="password must be at least 10 chars")
    categories = 0
    categories += bool(re.search(r"[a-z]", password))
    categories += bool(re.search(r"[A-Z]", password))
    categories += bool(re.search(r"\d", password))
    categories += bool(re.search(r"[^A-Za-z0-9]", password))
    if categories < 2:
        raise HTTPException(status_code=400, detail="password must include at least 2 character classes")


def _validate_handle(handle: str) -> None:
    if not re.fullmatch(r"@[A-Za-z0-9_]{3,31}", handle):
        raise HTTPException(status_code=400, detail="invalid handle format")


def _validate_email_format(email: str) -> None:
    if not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", email):
        raise HTTPException(status_code=400, detail="invalid email format")


def _me_response(user: User) -> MeResponse:
    return MeResponse(
        id=user.id,
        handle=user.handle,
        display_name=user.display_name,
        email=user.email,
        status_message=user.status_message,
    )


def _issue_auth_response(user: User, db: Session, device_id: str) -> AuthResponse:
    access_token = create_access_token(user.id)
    refresh_token, refresh_hash, expires_at = create_refresh_token()
    db.add(
        RefreshToken(
            id=str(uuid.uuid4()),
            user_id=user.id,
            token_hash=refresh_hash,
            device_id=device_id,
            expires_at=expires_at,
        )
    )
    db.commit()
    return AuthResponse(user=_me_response(user), access_token=access_token, refresh_token=refresh_token)


@app.post("/v1/auth/signup", response_model=AuthResponse)
def signup(payload: SignupRequest, request: Request, db: Session = Depends(get_db)) -> AuthResponse:
    limiter.check(f"signup:{_client_ip(request)}", limit=5, window_seconds=3600)

    email = _normalize_email(payload.email)
    handle = _normalize_handle(payload.handle)

    _validate_email_format(email)
    if not payload.display_name.strip():
        raise HTTPException(status_code=400, detail="display_name is required")
    _validate_password_strength(payload.password)
    _validate_handle(handle)

    if db.scalar(select(User.id).where(User.email == email)):
        raise HTTPException(status_code=409, detail="email already exists")
    if db.scalar(select(User.id).where(User.handle == handle)):
        raise HTTPException(status_code=409, detail="handle already exists")

    user = User(
        id=str(uuid.uuid4()),
        email=email,
        handle=handle,
        display_name=payload.display_name.strip(),
        password_hash=hash_password(payload.password),
    )
    db.add(user)
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(status_code=409, detail="email or handle already exists")
    db.refresh(user)
    return _issue_auth_response(user, db, payload.device_id or "ios-device")


@app.post("/v1/auth/login", response_model=AuthResponse)
def login(payload: LoginRequest, request: Request, db: Session = Depends(get_db)) -> AuthResponse:
    limiter.check(f"login:{_client_ip(request)}", limit=10, window_seconds=300)

    email = _normalize_email(payload.email)
    user = db.scalar(select(User).where(and_(User.email == email, User.deleted_at.is_(None))))
    if not user or not verify_password(payload.password, user.password_hash):
        raise HTTPException(status_code=401, detail="invalid email or password")
    return _issue_auth_response(user, db, payload.device_id)


@app.post("/v1/auth/refresh", response_model=AuthResponse)
def refresh(payload: RefreshRequest, request: Request, db: Session = Depends(get_db)) -> AuthResponse:
    limiter.check(f"refresh:{_client_ip(request)}", limit=30, window_seconds=300)

    refresh_hash = hash_refresh_token(payload.refresh_token)
    token_row = db.scalar(
        select(RefreshToken).where(
            and_(
                RefreshToken.token_hash == refresh_hash,
                RefreshToken.device_id == payload.device_id,
                RefreshToken.revoked_at.is_(None),
            )
        )
    )
    if not token_row:
        raise HTTPException(status_code=401, detail="invalid refresh token")
    if _aware(token_row.expires_at) < utc_now():
        raise HTTPException(status_code=401, detail="refresh token expired")

    user = db.get(User, token_row.user_id)
    if not user or user.deleted_at is not None:
        raise HTTPException(status_code=401, detail="user not found")

    token_row.revoked_at = utc_now()
    db.commit()
    return _issue_auth_response(user, db, payload.device_id)


@app.post("/v1/auth/logout")
def logout(
    payload: LogoutRequest,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> dict[str, str]:
    now = utc_now()
    if payload.refresh_token:
        refresh_hash = hash_refresh_token(payload.refresh_token)
        token_row = db.scalar(
            select(RefreshToken).where(
                and_(
                    RefreshToken.user_id == user.id,
                    RefreshToken.token_hash == refresh_hash,
                    RefreshToken.revoked_at.is_(None),
                )
            )
        )
        if token_row:
            token_row.revoked_at = now
    else:
        for row in db.scalars(
            select(RefreshToken).where(
                and_(RefreshToken.user_id == user.id, RefreshToken.revoked_at.is_(None))
            )
        ).all():
            row.revoked_at = now
    db.commit()
    return {"status": "ok"}


@app.get("/v1/auth/me", response_model=MeResponse)
def me(user: User = Depends(current_user)) -> MeResponse:
    return _me_response(user)


@app.patch("/v1/auth/me", response_model=MeResponse)
def update_me(
    payload: MeUpdateRequest,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> MeResponse:
    if payload.display_name is not None:
        new_name = payload.display_name.strip()
        if not new_name:
            raise HTTPException(status_code=400, detail="display_name is required")
        user.display_name = new_name
    if payload.status_message is not None:
        user.status_message = payload.status_message.strip() or None
    db.commit()
    db.refresh(user)
    return _me_response(user)


# ---------- Friends ----------


@app.get("/v1/friends", response_model=list[FriendSummaryResponse])
def list_friends(
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> list[FriendSummaryResponse]:
    friend_ids = db.scalars(
        select(Friendship.friend_user_id).where(Friendship.user_id == user.id)
    ).all()
    if not friend_ids:
        return []
    rows = db.scalars(
        select(User)
        .where(and_(User.deleted_at.is_(None), User.id.in_(list(friend_ids))))
        .order_by(User.display_name.asc())
    ).all()
    return [
        FriendSummaryResponse(
            id=row.id, handle=row.handle, display_name=row.display_name, status_message=row.status_message
        )
        for row in rows
    ]


@app.post("/v1/friends", response_model=FriendSummaryResponse)
def add_friend(
    payload: FriendAddRequest,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> FriendSummaryResponse:
    target_user: User | None = None
    if payload.handle and payload.handle.strip():
        handle = _normalize_handle(payload.handle)
        target_user = db.scalar(
            select(User).where(and_(User.handle == handle, User.deleted_at.is_(None)))
        )
    elif payload.user_id and payload.user_id.strip():
        target_user = db.get(User, payload.user_id.strip())
        if target_user and target_user.deleted_at is not None:
            target_user = None
    else:
        raise HTTPException(status_code=400, detail="user_id or handle is required")

    if not target_user:
        raise HTTPException(status_code=404, detail="user not found")
    if target_user.id == user.id:
        raise HTTPException(status_code=400, detail="cannot add yourself")

    existing = db.scalar(
        select(Friendship).where(
            and_(Friendship.user_id == user.id, Friendship.friend_user_id == target_user.id)
        )
    )
    if not existing:
        db.add(Friendship(user_id=user.id, friend_user_id=target_user.id))
        db.commit()

    return FriendSummaryResponse(
        id=target_user.id,
        handle=target_user.handle,
        display_name=target_user.display_name,
        status_message=target_user.status_message,
    )


@app.delete("/v1/friends/{friend_user_id}")
def remove_friend(
    friend_user_id: str,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> dict[str, str]:
    row = db.scalar(
        select(Friendship).where(
            and_(Friendship.user_id == user.id, Friendship.friend_user_id == friend_user_id)
        )
    )
    if row:
        db.delete(row)
        db.commit()
    return {"status": "ok"}


# ---------- Conversations ----------


def _ensure_member(db: Session, conversation_id: str, user_id: str) -> ConversationMember:
    row = db.scalar(
        select(ConversationMember).where(
            and_(
                ConversationMember.conversation_id == conversation_id,
                ConversationMember.user_id == user_id,
            )
        )
    )
    if not row:
        raise HTTPException(status_code=403, detail="not a conversation member")
    return row


def _member_ids(db: Session, conversation_id: str) -> list[str]:
    return list(
        db.scalars(
            select(ConversationMember.user_id).where(
                ConversationMember.conversation_id == conversation_id
            )
        ).all()
    )


def _dm_partner(db: Session, conversation_id: str, my_id: str) -> User | None:
    other_id = db.scalar(
        select(ConversationMember.user_id).where(
            and_(
                ConversationMember.conversation_id == conversation_id,
                ConversationMember.user_id != my_id,
            )
        )
    )
    return db.get(User, other_id) if other_id else None


def _conversation_summary(
    db: Session, conv: Conversation, member: ConversationMember, my_id: str
) -> ConversationSummaryResponse:
    last_msg = db.scalar(
        select(Message)
        .where(and_(Message.conversation_id == conv.id, Message.deleted_at.is_(None)))
        .order_by(Message.created_at.desc())
        .limit(1)
    )
    unread_conditions = [
        Message.conversation_id == conv.id,
        Message.sender_id != my_id,
        Message.deleted_at.is_(None),
    ]
    if member.last_read_at is not None:
        unread_conditions.append(Message.created_at > member.last_read_at)
    unread = db.scalar(select(func.count()).select_from(Message).where(and_(*unread_conditions))) or 0

    partner_info = None
    title = conv.title
    if conv.kind == "dm":
        partner = _dm_partner(db, conv.id, my_id)
        if partner:
            partner_info = PartnerInfo(id=partner.id, handle=partner.handle, display_name=partner.display_name)
            title = partner.display_name

    last_preview = None
    if last_msg:
        last_preview = "スタンプを送信しました" if last_msg.kind == "sticker" else last_msg.body

    return ConversationSummaryResponse(
        id=conv.id,
        kind=conv.kind,
        title=title,
        partner=partner_info,
        last_message=last_preview,
        last_message_at=last_msg.created_at if last_msg else conv.last_message_at,
        unread_count=int(unread),
    )


@app.post("/v1/conversations", response_model=ConversationSummaryResponse)
def create_conversation(
    payload: ConversationCreateRequest,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> ConversationSummaryResponse:
    kind = payload.kind.strip().lower()
    if kind != "dm":
        raise HTTPException(status_code=400, detail="only dm conversations are supported")
    if len(payload.member_ids) != 1:
        raise HTTPException(status_code=400, detail="dm requires exactly one friend user id")

    member_ids = set(payload.member_ids)
    member_ids.add(user.id)
    if len(member_ids) != 2:
        raise HTTPException(status_code=400, detail="invalid member set")

    # 同じ2人の DM は再利用 (非表示なら再表示)
    my_conv_ids = db.scalars(
        select(ConversationMember.conversation_id).where(ConversationMember.user_id == user.id)
    ).all()
    for conv_id in my_conv_ids:
        members = set(_member_ids(db, conv_id))
        if members == member_ids:
            conv = db.get(Conversation, conv_id)
            if conv and conv.kind == "dm":
                my_member = _ensure_member(db, conv.id, user.id)
                if my_member.hidden_at is not None:
                    my_member.hidden_at = None
                    db.commit()
                return _conversation_summary(db, conv, my_member, user.id)

    conv = Conversation(
        id=str(uuid.uuid4()),
        kind=kind,
        title=payload.title.strip() if payload.title else None,
        created_by=user.id,
    )
    db.add(conv)
    db.flush()

    for uid in member_ids:
        if not db.get(User, uid):
            db.rollback()
            raise HTTPException(status_code=404, detail=f"user not found: {uid}")
        db.add(
            ConversationMember(
                conversation_id=conv.id,
                user_id=uid,
                role="owner" if uid == user.id else "member",
            )
        )
    db.commit()

    my_member = _ensure_member(db, conv.id, user.id)
    return _conversation_summary(db, conv, my_member, user.id)


@app.get("/v1/conversations", response_model=list[ConversationSummaryResponse])
def list_conversations(
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> list[ConversationSummaryResponse]:
    memberships = db.scalars(
        select(ConversationMember).where(ConversationMember.user_id == user.id)
    ).all()

    result: list[ConversationSummaryResponse] = []
    for member in memberships:
        conv = db.get(Conversation, member.conversation_id)
        if not conv:
            continue
        # 非表示中でも、非表示後に新着があれば復活 (LINE 的挙動)
        if member.hidden_at is not None:
            new_msg = db.scalar(
                select(Message.id)
                .where(
                    and_(
                        Message.conversation_id == conv.id,
                        Message.created_at > member.hidden_at,
                        Message.deleted_at.is_(None),
                    )
                )
                .limit(1)
            )
            if not new_msg:
                continue
            member.hidden_at = None
            db.commit()
        result.append(_conversation_summary(db, conv, member, user.id))

    result.sort(key=lambda x: (x.last_message_at or datetime.min.replace(tzinfo=None)).isoformat(), reverse=True)
    return result


@app.delete("/v1/conversations/{conversation_id}")
def delete_conversation(
    conversation_id: str,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> dict[str, str]:
    member = _ensure_member(db, conversation_id, user.id)
    # 自分の一覧から非表示にするだけ。相手のトークは消さない (LINE 的挙動)
    member.hidden_at = utc_now()
    db.commit()
    return {"status": "ok"}


# ---------- Messages ----------


def _reaction_groups(db: Session, message_ids: list[str]) -> dict[str, list[ReactionGroup]]:
    if not message_ids:
        return {}
    rows = db.scalars(
        select(MessageReaction).where(MessageReaction.message_id.in_(message_ids))
    ).all()
    grouped: dict[str, dict[str, list[str]]] = {}
    for row in rows:
        grouped.setdefault(row.message_id, {}).setdefault(row.emoji, []).append(row.user_id)
    return {
        mid: [ReactionGroup(emoji=e, user_ids=uids) for e, uids in emojis.items()]
        for mid, emojis in grouped.items()
    }


def _reply_previews(db: Session, messages: list[Message]) -> dict[str, ReplyPreview]:
    reply_ids = [m.reply_to_id for m in messages if m.reply_to_id]
    if not reply_ids:
        return {}
    rows = db.scalars(select(Message).where(Message.id.in_(reply_ids))).all()
    previews: dict[str, ReplyPreview] = {}
    for row in rows:
        body = "送信取り消されたメッセージ" if row.deleted_at else row.body
        previews[row.id] = ReplyPreview(id=row.id, sender_id=row.sender_id, body=body[:120])
    return previews


def _message_response(
    msg: Message,
    viewer_id: str,
    reactions: dict[str, list[ReactionGroup]],
    replies: dict[str, ReplyPreview],
) -> MessageResponse:
    is_deleted = msg.deleted_at is not None
    return MessageResponse(
        id=msg.id,
        conversation_id=msg.conversation_id,
        sender_id=msg.sender_id,
        body="" if is_deleted else msg.body,
        # 変換前の原文は送信者本人にしか見せない
        original_body=msg.original_body if (msg.sender_id == viewer_id and not is_deleted) else None,
        kind=msg.kind,
        reply_to=replies.get(msg.reply_to_id) if msg.reply_to_id else None,
        reactions=reactions.get(msg.id, []),
        created_at=msg.created_at,
        is_deleted=is_deleted,
    )


@app.get("/v1/conversations/{conversation_id}/messages", response_model=MessagePage)
def list_messages(
    conversation_id: str,
    before_id: str | None = Query(default=None),
    limit: int = Query(default=50, ge=1, le=100),
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> MessagePage:
    _ensure_member(db, conversation_id, user.id)

    conditions = [Message.conversation_id == conversation_id]
    if before_id:
        anchor = db.get(Message, before_id)
        if anchor and anchor.conversation_id == conversation_id:
            conditions.append(Message.created_at < anchor.created_at)

    rows = list(
        db.scalars(
            select(Message)
            .where(and_(*conditions))
            .order_by(Message.created_at.desc())
            .limit(limit + 1)
        ).all()
    )
    has_more = len(rows) > limit
    rows = rows[:limit]
    rows.reverse()  # 古い順に戻す

    reactions = _reaction_groups(db, [m.id for m in rows])
    replies = _reply_previews(db, rows)

    partner_last_read_at = None
    partner_member = db.scalar(
        select(ConversationMember).where(
            and_(
                ConversationMember.conversation_id == conversation_id,
                ConversationMember.user_id != user.id,
            )
        )
    )
    if partner_member:
        partner_last_read_at = partner_member.last_read_at

    return MessagePage(
        messages=[_message_response(m, user.id, reactions, replies) for m in rows],
        partner_last_read_at=partner_last_read_at,
        has_more=has_more,
    )


def _broadcast_message(db: Session, msg: Message, sender_id: str) -> None:
    """新着メッセージを会話メンバー全員へ配信。原文は送信者にのみ含める。"""
    member_ids = _member_ids(db, msg.conversation_id)
    reactions = _reaction_groups(db, [msg.id])
    replies = _reply_previews(db, [msg])
    payload_by_user = {}
    for uid in member_ids:
        body = _message_response(msg, uid, reactions, replies)
        payload_by_user[uid] = {"type": "message.new", "message": body.model_dump(mode="json")}
    manager.notify_users_threadsafe(member_ids, payload_by_user)


@app.post("/v1/conversations/{conversation_id}/messages", response_model=MessageResponse)
def create_message(
    conversation_id: str,
    payload: MessageCreateRequest,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> MessageResponse:
    limiter.check(f"send:{user.id}", limit=60, window_seconds=60)
    _ensure_member(db, conversation_id, user.id)

    if not payload.body.strip():
        raise HTTPException(status_code=400, detail="body is required")

    kind = payload.kind if payload.kind in ("text", "sticker") else "text"
    if kind == "sticker":
        if payload.body.startswith("img:"):
            sticker = db.get(Sticker, payload.body[4:])
            if not sticker or sticker.deleted_at is not None:
                raise HTTPException(status_code=400, detail="sticker not found")
        elif payload.body.startswith("emoji:"):
            if len(payload.body) > 40:
                raise HTTPException(status_code=400, detail="invalid emoji sticker")
        else:
            raise HTTPException(status_code=400, detail="invalid sticker payload")

    existing = db.scalar(
        select(Message).where(
            and_(
                Message.conversation_id == conversation_id,
                Message.client_message_id == payload.client_message_id,
            )
        )
    )
    if existing:
        reactions = _reaction_groups(db, [existing.id])
        replies = _reply_previews(db, [existing])
        return _message_response(existing, user.id, reactions, replies)

    if payload.reply_to_id:
        target = db.get(Message, payload.reply_to_id)
        if not target or target.conversation_id != conversation_id:
            raise HTTPException(status_code=400, detail="invalid reply target")

    row = Message(
        id=str(uuid.uuid4()),
        conversation_id=conversation_id,
        sender_id=user.id,
        client_message_id=payload.client_message_id,
        body=payload.body,
        original_body=payload.original_body,
        kind=kind,
        reply_to_id=payload.reply_to_id,
    )
    db.add(row)

    conv = db.get(Conversation, conversation_id)
    if conv:
        conv.last_message_at = utc_now()

    # 新着で全員の非表示を解除 + 自分は既読に
    for member in db.scalars(
        select(ConversationMember).where(ConversationMember.conversation_id == conversation_id)
    ).all():
        member.hidden_at = None
        if member.user_id == user.id:
            member.last_read_at = utc_now()

    db.commit()
    db.refresh(row)

    _broadcast_message(db, row, user.id)

    # 相手がカドボットなら自動返信をスケジュール
    bot_id = getattr(app.state, "bot_user_id", None)
    if bot_id and bot_id != user.id and bot_id in _member_ids(db, conversation_id):
        bot.schedule_bot_reply(bot_id, conversation_id, row.id, payload.body, kind=kind)

    reactions = _reaction_groups(db, [row.id])
    replies = _reply_previews(db, [row])
    return _message_response(row, user.id, reactions, replies)


@app.delete("/v1/messages/{message_id}")
def unsend_message(
    message_id: str,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> dict[str, str]:
    msg = db.get(Message, message_id)
    if not msg or msg.deleted_at is not None:
        raise HTTPException(status_code=404, detail="message not found")
    if msg.sender_id != user.id:
        raise HTTPException(status_code=403, detail="only the sender can unsend")
    if _aware(msg.created_at) < utc_now() - timedelta(hours=UNSEND_WINDOW_HOURS):
        raise HTTPException(status_code=400, detail="unsend window expired")

    msg.deleted_at = utc_now()
    db.commit()

    member_ids = _member_ids(db, msg.conversation_id)
    manager.broadcast_threadsafe(
        member_ids,
        {"type": "message.deleted", "conversation_id": msg.conversation_id, "message_id": msg.id},
    )
    return {"status": "ok"}


@app.put("/v1/messages/{message_id}/reaction")
def set_reaction(
    message_id: str,
    payload: ReactionRequest,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> dict[str, str]:
    emoji = payload.emoji.strip()
    if not emoji or len(emoji) > 16:
        raise HTTPException(status_code=400, detail="invalid emoji")

    msg = db.get(Message, message_id)
    if not msg or msg.deleted_at is not None:
        raise HTTPException(status_code=404, detail="message not found")
    _ensure_member(db, msg.conversation_id, user.id)

    existing = db.get(MessageReaction, {"message_id": message_id, "user_id": user.id})
    if existing:
        existing.emoji = emoji
    else:
        db.add(MessageReaction(message_id=message_id, user_id=user.id, emoji=emoji))
    db.commit()

    _broadcast_reactions(db, msg)
    return {"status": "ok"}


@app.delete("/v1/messages/{message_id}/reaction")
def remove_reaction(
    message_id: str,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> dict[str, str]:
    msg = db.get(Message, message_id)
    if not msg:
        raise HTTPException(status_code=404, detail="message not found")
    _ensure_member(db, msg.conversation_id, user.id)

    existing = db.get(MessageReaction, {"message_id": message_id, "user_id": user.id})
    if existing:
        db.delete(existing)
        db.commit()
        _broadcast_reactions(db, msg)
    return {"status": "ok"}


def _broadcast_reactions(db: Session, msg: Message) -> None:
    reactions = _reaction_groups(db, [msg.id]).get(msg.id, [])
    member_ids = _member_ids(db, msg.conversation_id)
    manager.broadcast_threadsafe(
        member_ids,
        {
            "type": "reaction.updated",
            "conversation_id": msg.conversation_id,
            "message_id": msg.id,
            "reactions": [r.model_dump() for r in reactions],
        },
    )


def _mark_read(db: Session, conversation_id: str, user_id: str, up_to: datetime | None) -> datetime:
    member = _ensure_member(db, conversation_id, user_id)
    stamp = _aware(up_to) or utc_now()
    if member.last_read_at is None or _aware(member.last_read_at) < stamp:
        member.last_read_at = stamp
        db.commit()
    member_ids = _member_ids(db, conversation_id)
    manager.broadcast_threadsafe(
        member_ids,
        {
            "type": "read.updated",
            "conversation_id": conversation_id,
            "user_id": user_id,
            "last_read_at": member.last_read_at.isoformat() if member.last_read_at else None,
        },
    )
    return member.last_read_at or stamp


@app.post("/v1/conversations/{conversation_id}/read")
def mark_read(
    conversation_id: str,
    payload: ReadRequest,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> dict[str, str]:
    _mark_read(db, conversation_id, user.id, payload.up_to)
    return {"status": "ok"}


@app.get("/v1/messages/search", response_model=list[SearchResult])
def search_messages(
    q: str = Query(min_length=1, max_length=100),
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> list[SearchResult]:
    conv_ids = db.scalars(
        select(ConversationMember.conversation_id).where(ConversationMember.user_id == user.id)
    ).all()
    if not conv_ids:
        return []

    pattern = f"%{q.strip()}%"
    rows = list(
        db.scalars(
            select(Message)
            .where(
                and_(
                    Message.conversation_id.in_(list(conv_ids)),
                    Message.deleted_at.is_(None),
                    or_(Message.body.ilike(pattern), Message.original_body.ilike(pattern)),
                )
            )
            .order_by(Message.created_at.desc())
            .limit(50)
        ).all()
    )
    reactions = _reaction_groups(db, [m.id for m in rows])
    replies = _reply_previews(db, rows)

    results: list[SearchResult] = []
    for m in rows:
        conv = db.get(Conversation, m.conversation_id)
        title = conv.title if conv else None
        if conv and conv.kind == "dm":
            partner = _dm_partner(db, conv.id, user.id)
            if partner:
                title = partner.display_name
        results.append(
            SearchResult(
                message=_message_response(m, user.id, reactions, replies),
                conversation_title=title,
            )
        )
    return results


# ---------- スタンプ ----------

MAX_STICKERS_PER_USER = 50
MAX_STICKER_BYTES = 500_000
ALLOWED_STICKER_TYPES = {"image/png", "image/jpeg", "image/webp"}

_IMAGE_SIGNATURES = [
    (b"\x89PNG\r\n\x1a\n", "image/png"),
    (b"\xff\xd8\xff", "image/jpeg"),
    (b"RIFF", "image/webp"),  # RIFF....WEBP
]


def _sniff_image(data: bytes) -> str | None:
    for sig, mime in _IMAGE_SIGNATURES:
        if data.startswith(sig):
            if mime == "image/webp" and data[8:12] != b"WEBP":
                continue
            return mime
    return None


@app.get("/v1/stickers", response_model=list[StickerMeta])
def list_stickers(
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> list[StickerMeta]:
    rows = db.scalars(
        select(Sticker)
        .where(and_(Sticker.owner_id == user.id, Sticker.deleted_at.is_(None)))
        .order_by(Sticker.created_at.desc())
    ).all()
    return [StickerMeta(id=r.id, created_at=r.created_at) for r in rows]


@app.post("/v1/stickers", response_model=StickerMeta)
def upload_sticker(
    payload: StickerUploadRequest,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> StickerMeta:
    limiter.check(f"sticker:{user.id}", limit=20, window_seconds=3600)

    count = db.scalar(
        select(func.count())
        .select_from(Sticker)
        .where(and_(Sticker.owner_id == user.id, Sticker.deleted_at.is_(None)))
    ) or 0
    if count >= MAX_STICKERS_PER_USER:
        raise HTTPException(status_code=400, detail="sticker limit reached")

    try:
        data = base64.b64decode(payload.image_base64, validate=True)
    except (binascii.Error, ValueError):
        raise HTTPException(status_code=400, detail="invalid base64 image")

    if len(data) > MAX_STICKER_BYTES:
        raise HTTPException(status_code=400, detail="sticker too large (max 500KB)")
    if len(data) < 100:
        raise HTTPException(status_code=400, detail="image data too small")

    sniffed = _sniff_image(data)
    if sniffed is None or payload.content_type not in ALLOWED_STICKER_TYPES:
        raise HTTPException(status_code=400, detail="unsupported image type (png/jpeg/webp)")

    row = Sticker(
        id=str(uuid.uuid4()),
        owner_id=user.id,
        content_type=sniffed,  # 申告値ではなく実データの判定結果を信用する
        data=data,
    )
    db.add(row)
    db.commit()
    return StickerMeta(id=row.id, created_at=row.created_at)


@app.get("/v1/stickers/{sticker_id}/image")
def sticker_image(
    sticker_id: str,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> Response:
    row = db.get(Sticker, sticker_id)
    if not row or row.deleted_at is not None:
        raise HTTPException(status_code=404, detail="sticker not found")
    # IDはUUIDで推測不能。認証済みユーザーのみ取得可 (受信者も表示できる必要があるため所有者限定にはしない)
    return Response(
        content=row.data,
        media_type=row.content_type,
        headers={"Cache-Control": "private, max-age=86400, immutable"},
    )


@app.delete("/v1/stickers/{sticker_id}")
def delete_sticker(
    sticker_id: str,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> dict[str, str]:
    row = db.get(Sticker, sticker_id)
    if row and row.owner_id == user.id and row.deleted_at is None:
        row.deleted_at = utc_now()
        db.commit()
    return {"status": "ok"}


# ---------- やわらか変換 (Gemini + フォールバック) ----------


def _gemini_analyze(text: str, api_key: str) -> AnalyzeResponse | None:
    prompt = f"""あなたは「攻撃的な日本語を、意味を保ったまま丁寧な日本語へ通訳するエンジン」です。
説教や注意はせず、必ず「通訳結果」を返してください。
以下の入力文を評価し、必ずJSONのみで返答してください。コードブロックは禁止。

入力文:
{text}

出力JSONスキーマ:
{{
  "should_review": true/false,
  "severity": "low|medium|high",
  "emotion": "neutral|anger|sadness|anxiety|joy",
  "detected_expressions": ["..."],
  "suggested_text": "...",
  "reasons": ["..."],
  "analysis_summary": "..."
}}

要件:
- 元の意図・強さを保ちつつ、暴言/侮辱/威圧を避けた丸い言い方へ変換
- 単語1つ（例: バカ）でも必ず通訳結果を返す
- 「そんなことを言ってはいけません」等の説教文は出さない
- 問題がない場合は suggested_text を原文のまま返してよい
- reasons は1件以上
"""
    result = gemini.generate_json(prompt, api_key)
    suggested = str(result.get("suggested_text", "")).strip()
    if _looks_like_admonition(suggested):
        retry_prompt = f"""あなたは日本語の通訳者です。次の文を、同じ意味のまま、角が立たない言い方に変換してください。
禁止: 説教・注意・規範説明
必須: 変換後の文だけ返す

入力:
{text}
"""
        direct = gemini.generate_text(retry_prompt, api_key)
        if direct and not _looks_like_admonition(direct):
            suggested = direct

    if not suggested:
        return None

    return AnalyzeResponse(
        message_id="",
        should_review=bool(result.get("should_review", False)),
        severity=str(result.get("severity", "low")),
        emotion=str(result.get("emotion", "neutral")),
        detected_expressions=[str(x) for x in result.get("detected_expressions", [])],
        original_text=text,
        suggested_text=suggested,
        reasons=[str(x) for x in result.get("reasons", [])] or ["判定理由を取得できませんでした"],
        analysis_summary=str(result.get("analysis_summary", "")),
        engine="gemini",
    )


ADMONITION_PHRASES = [
    "より丁寧な表現をご検討ください",
    "言ってはいけません",
    "不適切です",
    "控えてください",
    "やめましょう",
]


def _looks_like_admonition(text: str) -> bool:
    normalized = text.strip()
    if not normalized:
        return True
    return any(phrase in normalized for phrase in ADMONITION_PHRASES)


def _fallback_analyze(text: str) -> AnalyzeResponse:
    softened = softener.soften(text)
    changed = softened.text != text
    return AnalyzeResponse(
        message_id="",
        should_review=changed,
        severity=softened.severity,
        emotion=softened.emotion,
        detected_expressions=softened.detected,
        original_text=text,
        suggested_text=softened.text,
        reasons=softened.reasons,
        analysis_summary=(
            "AIが混み合っているため、簡易変換でやわらかくしました。" if changed
            else "AIが混み合っていますが、この文はそのまま送れそうです。"
        ),
        engine="fallback",
    )


@app.post("/v1/messages/analyze", response_model=AnalyzeResponse)
def analyze_message(
    payload: AnalyzeRequest,
    user: User = Depends(current_user),
    db: Session = Depends(get_db),
) -> AnalyzeResponse:
    limiter.check(f"analyze:{user.id}", limit=30, window_seconds=60)

    text = payload.text.strip()
    if not text:
        raise HTTPException(status_code=400, detail="text is required")

    api_key = os.getenv("GEMINI_API_KEY", "").strip()
    response: AnalyzeResponse | None = None

    if api_key:
        try:
            response = _gemini_analyze(text, api_key)
        except gemini.GeminiUnavailable:
            response = None

    if response is None:
        response = _fallback_analyze(text)

    response.message_id = payload.message_id
    return response


# ---------- WebSocket ----------


@app.websocket("/v1/ws")
async def websocket_endpoint(websocket: WebSocket, token: str = Query(default="")):
    db = SessionLocal()
    try:
        user = _user_from_token(token, db)
    except HTTPException:
        db.close()
        await websocket.close(code=4401)
        return
    finally:
        if db.is_active:
            db.close()

    await websocket.accept()
    await manager.connect(user.id, websocket)

    try:
        while True:
            data = await websocket.receive_json()
            event_type = data.get("type")

            if event_type == "typing":
                conversation_id = str(data.get("conversation_id", ""))
                is_typing = bool(data.get("is_typing", True))
                if not conversation_id:
                    continue
                db = SessionLocal()
                try:
                    member_ids = _member_ids(db, conversation_id)
                    if user.id not in member_ids:
                        continue
                finally:
                    db.close()
                others = [uid for uid in member_ids if uid != user.id]
                for uid in others:
                    await manager.send_to_user(
                        uid,
                        {
                            "type": "typing",
                            "conversation_id": conversation_id,
                            "user_id": user.id,
                            "is_typing": is_typing,
                        },
                    )

            elif event_type == "read":
                conversation_id = str(data.get("conversation_id", ""))
                if not conversation_id:
                    continue
                db = SessionLocal()
                try:
                    try:
                        _mark_read(db, conversation_id, user.id, None)
                    except HTTPException:
                        pass
                finally:
                    db.close()

            elif event_type == "ping":
                await websocket.send_json({"type": "pong"})

    except WebSocketDisconnect:
        pass
    except Exception:
        pass
    finally:
        await manager.disconnect(user.id, websocket)
