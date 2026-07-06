from datetime import datetime

from pydantic import BaseModel, Field

# ---------- Auth ----------


class SignupRequest(BaseModel):
    email: str = Field(max_length=255)
    password: str = Field(max_length=128)
    display_name: str = Field(max_length=64)
    handle: str = Field(max_length=32)
    device_id: str = Field(default="ios-device", max_length=128)


class LoginRequest(BaseModel):
    email: str = Field(max_length=255)
    password: str = Field(max_length=128)
    device_id: str = Field(max_length=128)


class RefreshRequest(BaseModel):
    refresh_token: str = Field(max_length=256)
    device_id: str = Field(max_length=128)


class LogoutRequest(BaseModel):
    refresh_token: str | None = Field(default=None, max_length=256)


class MeResponse(BaseModel):
    id: str
    handle: str
    display_name: str
    email: str
    status_message: str | None = None


class MeUpdateRequest(BaseModel):
    display_name: str | None = Field(default=None, max_length=64)
    status_message: str | None = Field(default=None, max_length=160)


class AuthResponse(BaseModel):
    user: MeResponse
    access_token: str
    refresh_token: str


# ---------- Friends ----------


class FriendSummaryResponse(BaseModel):
    id: str
    handle: str
    display_name: str
    status_message: str | None = None


class FriendAddRequest(BaseModel):
    user_id: str | None = Field(default=None, max_length=36)
    handle: str | None = Field(default=None, max_length=32)


# ---------- Conversations ----------


class ConversationCreateRequest(BaseModel):
    kind: str = Field(max_length=8)
    member_ids: list[str] = Field(max_length=1)
    title: str | None = Field(default=None, max_length=64)


class PartnerInfo(BaseModel):
    id: str
    handle: str
    display_name: str


class ConversationSummaryResponse(BaseModel):
    id: str
    kind: str
    title: str | None
    partner: PartnerInfo | None = None
    last_message: str | None = None
    last_message_at: datetime | None = None
    unread_count: int = 0


# ---------- Messages ----------


class ReactionGroup(BaseModel):
    emoji: str
    user_ids: list[str]


class ReplyPreview(BaseModel):
    id: str
    sender_id: str
    body: str


class MessageCreateRequest(BaseModel):
    client_message_id: str = Field(max_length=36)
    body: str = Field(max_length=4000)
    original_body: str | None = Field(default=None, max_length=4000)
    kind: str = Field(default="text", max_length=16)
    reply_to_id: str | None = Field(default=None, max_length=36)


class MessageResponse(BaseModel):
    id: str
    conversation_id: str
    sender_id: str
    body: str
    original_body: str | None = None
    kind: str
    reply_to: ReplyPreview | None = None
    reactions: list[ReactionGroup] = []
    created_at: datetime
    is_deleted: bool = False


class MessagePage(BaseModel):
    messages: list[MessageResponse]
    partner_last_read_at: datetime | None = None
    has_more: bool = False


class ReactionRequest(BaseModel):
    emoji: str = Field(max_length=16)


class ReadRequest(BaseModel):
    # 省略時は「今」まで既読
    up_to: datetime | None = None


class SearchResult(BaseModel):
    message: MessageResponse
    conversation_title: str | None


# ---------- Stickers ----------


class StickerMeta(BaseModel):
    id: str
    created_at: datetime


class StickerUploadRequest(BaseModel):
    # クライアント側で512px以下に縮小したPNG/JPEG/WebPをbase64で送る
    image_base64: str = Field(max_length=1_400_000)  # base64で約1MB → 実データ約750KB
    content_type: str = Field(max_length=32)


# ---------- Analyze (やわらか変換) ----------


class AnalyzeRequest(BaseModel):
    message_id: str = Field(max_length=64)
    conversation_id: str = Field(max_length=64)
    text: str = Field(max_length=2000)
    tone_preference: str = Field(default="gentle", max_length=16)
    language: str = Field(default="ja", max_length=8)
    recent_messages: list[str] = Field(default=[], max_length=10)


class AnalyzeResponse(BaseModel):
    message_id: str
    should_review: bool
    severity: str
    emotion: str
    detected_expressions: list[str]
    original_text: str
    suggested_text: str
    reasons: list[str]
    analysis_summary: str
    engine: str = "gemini"  # gemini | fallback
