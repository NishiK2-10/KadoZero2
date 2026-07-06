//
//  APIClient.swift
//  KadoZero
//
//  型安全な API クライアント。全リクエスト共通の組み立て/検証を一本化。
//

import Foundation

struct APIClient: Sendable {
    let baseURL: String

    init(baseURL: String? = nil) {
        if let baseURL {
            self.baseURL = baseURL
        } else {
            let mapped = Bundle.main.object(forInfoDictionaryKey: "KADOZERO_API_BASE_URL") as? String
            self.baseURL = mapped?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }

    /// wss:// 用のベース URL
    var webSocketBaseURL: String {
        baseURL
            .replacingOccurrences(of: "https://", with: "wss://")
            .replacingOccurrences(of: "http://", with: "ws://")
    }

    // MARK: - 低レベルリクエスト

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    private func makeRequest(
        path: String,
        method: String,
        accessToken: String? = nil,
        body: Data? = nil,
        queryItems: [URLQueryItem] = []
    ) throws -> URLRequest {
        guard Self.isUsableURL(baseURL) else {
            throw APIClientError.missingOrInvalidBaseURL(baseURL)
        }
        guard var components = URLComponents(string: baseURL + path) else {
            throw APIClientError.invalidURL
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw APIClientError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let accessToken {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    @discardableResult
    private func send<Response: Decodable>(
        _ type: Response.Type,
        path: String,
        method: String,
        accessToken: String? = nil,
        body: (some Encodable)? = Optional<Int>.none,
        queryItems: [URLQueryItem] = []
    ) async throws -> Response {
        let bodyData = try body.map { try KZJSON.encoder.encode($0) }
        let request = try makeRequest(
            path: path, method: method, accessToken: accessToken, body: bodyData, queryItems: queryItems
        )
        let (data, response) = try await Self.session.data(for: request)
        try Self.validate(response, data: data)
        return try KZJSON.decoder.decode(Response.self, from: data)
    }

    private struct StatusResponse: Decodable { let status: String }

    // MARK: - Auth

    func login(email: String, password: String, deviceID: String) async throws -> AuthResponse {
        try await send(
            AuthResponse.self, path: "/v1/auth/login", method: "POST",
            body: LoginRequest(email: email, password: password, deviceId: deviceID)
        )
    }

    func signup(
        email: String, password: String, displayName: String, handle: String, deviceID: String
    ) async throws -> AuthResponse {
        try await send(
            AuthResponse.self, path: "/v1/auth/signup", method: "POST",
            body: SignupRequest(
                email: email, password: password, displayName: displayName, handle: handle, deviceId: deviceID
            )
        )
    }

    func refresh(refreshToken: String, deviceID: String) async throws -> AuthResponse {
        try await send(
            AuthResponse.self, path: "/v1/auth/refresh", method: "POST",
            body: RefreshRequest(refreshToken: refreshToken, deviceId: deviceID)
        )
    }

    func logout(accessToken: String, refreshToken: String?) async throws {
        _ = try await send(
            StatusResponse.self, path: "/v1/auth/logout", method: "POST",
            accessToken: accessToken,
            body: LogoutRequest(refreshToken: refreshToken)
        )
    }

    func me(accessToken: String) async throws -> MeResponse {
        try await send(MeResponse.self, path: "/v1/auth/me", method: "GET", accessToken: accessToken)
    }

    func updateMe(
        accessToken: String, displayName: String? = nil, statusMessage: String? = nil
    ) async throws -> MeResponse {
        try await send(
            MeResponse.self, path: "/v1/auth/me", method: "PATCH",
            accessToken: accessToken,
            body: MeUpdateRequest(displayName: displayName, statusMessage: statusMessage)
        )
    }

    // MARK: - Friends

    func fetchFriends(accessToken: String) async throws -> [FriendSummary] {
        try await send([FriendSummary].self, path: "/v1/friends", method: "GET", accessToken: accessToken)
    }

    func addFriend(accessToken: String, handle: String? = nil, userID: String? = nil) async throws -> FriendSummary {
        try await send(
            FriendSummary.self, path: "/v1/friends", method: "POST",
            accessToken: accessToken,
            body: FriendAddRequest(userId: userID, handle: handle)
        )
    }

    func removeFriend(accessToken: String, friendUserID: String) async throws {
        _ = try await send(
            StatusResponse.self, path: "/v1/friends/\(friendUserID)", method: "DELETE", accessToken: accessToken
        )
    }

    // MARK: - Conversations

    func fetchConversations(accessToken: String) async throws -> [ConversationSummary] {
        try await send([ConversationSummary].self, path: "/v1/conversations", method: "GET", accessToken: accessToken)
    }

    func createConversation(
        accessToken: String, kind: String, memberIDs: [String], title: String? = nil
    ) async throws -> ConversationSummary {
        try await send(
            ConversationSummary.self, path: "/v1/conversations", method: "POST",
            accessToken: accessToken,
            body: ConversationCreateRequest(kind: kind, memberIds: memberIDs, title: title)
        )
    }

    func hideConversation(accessToken: String, conversationID: String) async throws {
        _ = try await send(
            StatusResponse.self, path: "/v1/conversations/\(conversationID)", method: "DELETE",
            accessToken: accessToken
        )
    }

    // MARK: - Messages

    func fetchMessages(
        accessToken: String, conversationID: String, beforeID: String? = nil, limit: Int = 50
    ) async throws -> MessagePage {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let beforeID {
            query.append(URLQueryItem(name: "before_id", value: beforeID))
        }
        return try await send(
            MessagePage.self, path: "/v1/conversations/\(conversationID)/messages", method: "GET",
            accessToken: accessToken, queryItems: query
        )
    }

    func sendMessage(
        accessToken: String,
        conversationID: String,
        clientMessageID: String,
        body: String,
        originalBody: String?,
        replyToID: String? = nil,
        kind: String = "text"
    ) async throws -> MessageDTO {
        try await send(
            MessageDTO.self, path: "/v1/conversations/\(conversationID)/messages", method: "POST",
            accessToken: accessToken,
            body: MessageCreateRequest(
                clientMessageId: clientMessageID,
                body: body,
                originalBody: originalBody,
                kind: kind,
                replyToId: replyToID
            )
        )
    }

    // MARK: - スタンプ

    func fetchStickers(accessToken: String) async throws -> [StickerMeta] {
        try await send([StickerMeta].self, path: "/v1/stickers", method: "GET", accessToken: accessToken)
    }

    func uploadSticker(accessToken: String, pngData: Data) async throws -> StickerMeta {
        try await send(
            StickerMeta.self, path: "/v1/stickers", method: "POST",
            accessToken: accessToken,
            body: StickerUploadRequest(
                imageBase64: pngData.base64EncodedString(),
                contentType: "image/png"
            )
        )
    }

    func deleteSticker(accessToken: String, stickerID: String) async throws {
        _ = try await send(
            StatusResponse.self, path: "/v1/stickers/\(stickerID)", method: "DELETE", accessToken: accessToken
        )
    }

    /// スタンプ画像の生データ取得 (認証付き)
    func fetchStickerImage(accessToken: String, stickerID: String) async throws -> Data {
        let request = try makeRequest(
            path: "/v1/stickers/\(stickerID)/image", method: "GET", accessToken: accessToken
        )
        let (data, response) = try await Self.session.data(for: request)
        try Self.validate(response, data: data)
        return data
    }

    func unsendMessage(accessToken: String, messageID: String) async throws {
        _ = try await send(
            StatusResponse.self, path: "/v1/messages/\(messageID)", method: "DELETE", accessToken: accessToken
        )
    }

    func setReaction(accessToken: String, messageID: String, emoji: String) async throws {
        _ = try await send(
            StatusResponse.self, path: "/v1/messages/\(messageID)/reaction", method: "PUT",
            accessToken: accessToken,
            body: ReactionRequest(emoji: emoji)
        )
    }

    func removeReaction(accessToken: String, messageID: String) async throws {
        _ = try await send(
            StatusResponse.self, path: "/v1/messages/\(messageID)/reaction", method: "DELETE",
            accessToken: accessToken
        )
    }

    func markRead(accessToken: String, conversationID: String) async throws {
        _ = try await send(
            StatusResponse.self, path: "/v1/conversations/\(conversationID)/read", method: "POST",
            accessToken: accessToken,
            body: ReadRequest(upTo: nil)
        )
    }

    func searchMessages(accessToken: String, query: String) async throws -> [SearchResult] {
        try await send(
            [SearchResult].self, path: "/v1/messages/search", method: "GET",
            accessToken: accessToken,
            queryItems: [URLQueryItem(name: "q", value: query)]
        )
    }

    // MARK: - やわらか変換

    func analyzeMessage(
        accessToken: String, conversationID: String, text: String, recentMessages: [String]
    ) async throws -> AnalyzeResponse {
        try await send(
            AnalyzeResponse.self, path: "/v1/messages/analyze", method: "POST",
            accessToken: accessToken,
            body: AnalyzeRequest(
                messageId: UUID().uuidString,
                conversationId: conversationID,
                text: text,
                tonePreference: "gentle",
                language: "ja",
                recentMessages: recentMessages
            )
        )
    }

    // MARK: - 検証

    private static func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw APIClientError.invalidResponse
        }
        switch http.statusCode {
        case 200...299:
            return
        case 401:
            throw APIClientError.unauthorized
        case 429:
            throw APIClientError.rateLimited
        default:
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
            throw APIClientError.httpStatus(code: http.statusCode, detail: detail)
        }
    }

    private static func isUsableURL(_ value: String) -> Bool {
        guard !value.isEmpty, !value.contains("$(") else { return false }
        guard let url = URL(string: value), let scheme = url.scheme else { return false }
        return scheme == "http" || scheme == "https"
    }
}

// MARK: - エラー

enum APIClientError: LocalizedError {
    case invalidURL
    case invalidResponse
    case unauthorized
    case rateLimited
    case httpStatus(code: Int, detail: String?)
    case missingOrInvalidBaseURL(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "API URLが不正です。"
        case .invalidResponse:
            return "サーバー応答を解釈できませんでした。"
        case .unauthorized:
            return "認証の有効期限が切れました。再ログインしてください。"
        case .rateLimited:
            return "リクエストが集中しています。少し待ってからお試しください。"
        case .httpStatus(let code, let detail):
            if let detail, !detail.isEmpty {
                return Self.localizedDetail(detail) ?? "サーバーエラーが発生しました。(HTTP \(code))"
            }
            return "サーバーエラーが発生しました。(HTTP \(code))"
        case .missingOrInvalidBaseURL(let value):
            if value.isEmpty {
                return "KADOZERO_API_BASE_URL が未設定です。Config/Local.xcconfig を確認してください。"
            }
            return "KADOZERO_API_BASE_URL が不正です: \(value)"
        }
    }

    private static func localizedDetail(_ detail: String) -> String? {
        let map: [String: String] = [
            "email already exists": "このメールアドレスは既に登録されています。",
            "handle already exists": "このハンドルは既に使われています。",
            "invalid email or password": "メールアドレスかパスワードが正しくありません。",
            "invalid handle format": "ハンドルは @ + 半角英数字/アンダースコア 3〜31文字です。",
            "password must be at least 10 chars": "パスワードは10文字以上にしてください。",
            "password must include at least 2 character classes": "パスワードには英字/数字/記号のうち2種類以上を含めてください。",
            "user not found": "ユーザーが見つかりませんでした。",
            "cannot add yourself": "自分自身は追加できません。",
            "unsend window expired": "送信から24時間以上経ったメッセージは取り消せません。",
            "only the sender can unsend": "自分が送ったメッセージだけ取り消せます。",
            "invalid email format": "メールアドレスの形式が正しくありません。",
        ]
        return map[detail]
    }

    static func isUnauthorized(_ error: Error) -> Bool {
        if let apiError = error as? APIClientError {
            switch apiError {
            case .unauthorized:
                return true
            case .httpStatus(let code, _):
                return code == 401
            default:
                return false
            }
        }
        return false
    }
}
