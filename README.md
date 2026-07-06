# KadoZero 2

誰も傷つけない、世界一優しいチャットアプリ。

KadoZero は、送信文を AI (Gemini) でやわらかい表現に変換してから相手に届ける 1対1 メッセンジャーです。v2 では LINE 級のコア機能・リアルタイム通信・AI フォールバック・セキュリティ強化を実装し、App Store リリース水準を目指した構成に刷新しました。

## 主な機能

### メッセンジャー (LINE ライクなコア機能)
- WebSocket によるリアルタイム新着受信 (自動再接続 / 指数バックオフ / ping keepalive)
- 既読表示 (「既読」+ 時刻)
- 送信取消 (24時間以内 / 相手側には「送信を取り消しました」表示)
- リプライ (バブルをスワイプ or 長押しメニュー)
- リアクション (❤️😂😮😢👍🙏 / 長押しで選択、1人1リアクション)
- 入力中インジケータ (typing、2秒スロットル)
- 未読バッジ / トーク一覧のリアルタイム並び替え
- メッセージ全文検索 (トーク一覧の検索バーからサーバー検索)
- 日付セパレータ / 過去メッセージの追加読込 (ページネーション)
- トーク削除は「自分の一覧から非表示」(相手側には残る。新着で復活)
- 友だち追加は @ハンドル 入力 (UUID 手入力を廃止)
- プロフィール (表示名 + ステータスメッセージ) / ハンドル共有

### AI やわらか変換 + フォールバック
- 通常時: Gemini が文脈を見て変換 (`engine: "gemini"`)
- Gemini が使用制限 (429) や障害のとき: サーバー内蔵のルールベース変換エンジンが即座に代替 (`engine: "fallback"`)。辞書 + 正規表現で暴言・威圧・命令口調を丸い表現に置換するため、**AI が止まっても送信は絶対に止まらない**
- サーキットブレーカー: 連続失敗や quota 超過を検知すると一定時間 Gemini をスキップし、応答を高速化
- 変換前の原文は送信者本人にしか返さない (受信者・WS 配信では常に秘匿)

### セキュリティ
- トークンは iOS Keychain 保存 (`AfterFirstUnlockThisDeviceOnly`)。再起動してもログイン維持
- アクセストークン失効時は自動リフレッシュ → 1回だけリトライ (単一飛行)
- リフレッシュトークンはローテーション + 再利用検知 (使用済みは 401)
- `/v1/messages/analyze` を認証必須化 (旧版は誰でも叩けた)
- レート制限 (ログイン 10/5分・登録 5/時・変換 30/分・送信 60/分)
- Gemini API キーを URL クエリからヘッダー送信に変更 (ログ漏えい対策)
- 入力バリデーション (メール形式 / パスワード強度 / 文字数上限)
- `ITSAppUsesNonExemptEncryption` 設定済み (審査用)

## 技術スタック

- iOS: SwiftUI (@Observable / Swift Testing), iOS 26
- API: FastAPI (Python) + WebSocket
- DB: PostgreSQL (開発時は SQLite も可)
- Auth: JWT + Argon2 + リフレッシュトークンローテーション
- AI: Gemini API + ルールベースフォールバック
- Hosting: Render (Web Service + PostgreSQL)

## ディレクトリ構成

```text
KadoZero/
  KadoZero/                  # iOSアプリ本体
    APIClient.swift          #   型安全APIクライアント
    SessionStore.swift       #   認証状態 + トークン自動リフレッシュ
    Keychain.swift           #   Keychain ラッパー
    RealtimeService.swift    #   WebSocket (自動再接続)
    ConversationView*.swift  #   トーク画面 (既読/取消/リプライ/リアクション)
    ChatListView.swift       #   トーク一覧 (リアルタイム反映/検索)
    FriendsView.swift        #   友だち (@ハンドル追加)
  backend/                   # FastAPIバックエンド
    app/main.py              #   全ルート + WebSocket
    app/softener.py          #   ルールベース変換 (AIフォールバック)
    app/gemini.py            #   Geminiクライアント + サーキットブレーカー
    app/realtime.py          #   WebSocket接続管理
    app/ratelimit.py         #   レートリミッタ
  docs/                      # 仕様・メモ
```

## ローカル開発

### 1. Backend

```bash
cd KadoZero/backend
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```

`.env`（例）

```env
DATABASE_URL=postgresql+psycopg://<user>:<password>@127.0.0.1:5432/<db>
# ローカル検証なら DATABASE_URL=sqlite:///./dev.db でも可
JWT_SECRET=<your-secret>
GEMINI_API_KEY=<your-gemini-key>   # 未設定でもフォールバックで動作する
ACCESS_TOKEN_EXPIRE_MINUTES=15
REFRESH_TOKEN_EXPIRE_DAYS=30
```

> **注意 (v1 からの移行)**: DB スキーマが拡張されています (reactions / reply_to_id / hidden_at / last_message_at / status_message 等)。新規 DB での運用を推奨します。

### 2. iOS

- Xcode の Build Settings (`KADOZERO_API_BASE_URL`) に API URL を設定 (詳細は docs/セットアップ完全ガイド.md)

```xcconfig
KADOZERO_API_BASE_URL = https://<your-api-host>
```

- Bundle ID: `com.nishik.kadozero2` (v1 とは別アプリとして共存可能)

## Render デプロイ

- Web Service
  - Root Directory: `KadoZero/backend`
  - Build Command: `pip install -r requirements.txt`
  - Start Command: `uvicorn app.main:app --host 0.0.0.0 --port $PORT`
- 環境変数: `DATABASE_URL` / `JWT_SECRET` / `GEMINI_API_KEY` / `ACCESS_TOKEN_EXPIRE_MINUTES` / `REFRESH_TOKEN_EXPIRE_DAYS`
- WebSocket は同一サービスの `/v1/ws` で動作 (Render は WS 対応)

## API 概要

| Method | Path | 説明 |
|---|---|---|
| POST | /v1/auth/signup, login, refresh, logout | 認証 (refresh はローテーション) |
| GET/PATCH | /v1/auth/me | プロフィール取得 / 更新 |
| GET/POST/DELETE | /v1/friends | 友だち (handle または user_id で追加) |
| GET/POST/DELETE | /v1/conversations | DM 作成 (重複自動再利用) / 一覧 (未読数付き) / 非表示 |
| GET/POST | /v1/conversations/{id}/messages | ページネーション取得 / 送信 (リプライ対応・冪等) |
| POST | /v1/conversations/{id}/read | 既読化 |
| DELETE | /v1/messages/{id} | 送信取消 (24h以内・送信者のみ) |
| PUT/DELETE | /v1/messages/{id}/reaction | リアクション設定 / 解除 |
| GET | /v1/messages/search?q= | 全文検索 |
| POST | /v1/messages/analyze | やわらか変換 (要認証・フォールバック内蔵) |
| WS | /v1/ws?token= | リアルタイム (message.new / message.deleted / reaction.updated / read.updated / typing) |

## ライセンス

MIT
