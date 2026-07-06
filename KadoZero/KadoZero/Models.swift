//
//  Models.swift
//  KadoZero
//
//  API DTO 定義。JSON は snake_case ⇄ Swift は camelCase。
//

import Foundation

// MARK: - JSON 変換共通

enum KZJSON {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = KZJSON.isoWithFraction.date(from: string) ?? KZJSON.iso.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid date: \(string)")
        }
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static let isoWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

// MARK: - 認証 / ユーザー

struct LoginRequest: Codable {
    let email: String
    let password: String
    let deviceId: String
}

struct SignupRequest: Codable {
    let email: String
    let password: String
    let displayName: String
    let handle: String
    let deviceId: String
}

struct RefreshRequest: Codable {
    let refreshToken: String
    let deviceId: String
}

struct LogoutRequest: Codable {
    let refreshToken: String?
}

struct MeResponse: Codable, Identifiable, Equatable {
    let id: String
    let handle: String
    let displayName: String
    let email: String
    let statusMessage: String?
}

struct MeUpdateRequest: Codable {
    var displayName: String?
    var statusMessage: String?
}

struct AuthResponse: Codable {
    let user: MeResponse
    let accessToken: String
    let refreshToken: String
}

// MARK: - 友だち

struct FriendSummary: Codable, Identifiable, Equatable {
    let id: String
    let handle: String
    let displayName: String
    let statusMessage: String?
}

struct FriendAddRequest: Codable {
    var userId: String?
    var handle: String?
}

// MARK: - 会話

struct PartnerInfo: Codable, Hashable {
    let id: String
    let handle: String
    let displayName: String
}

struct ConversationSummary: Codable, Identifiable, Hashable {
    let id: String
    let kind: String
    let title: String?
    let partner: PartnerInfo?
    var lastMessage: String?
    var lastMessageAt: Date?
    var unreadCount: Int

    var displayTitle: String {
        partner?.displayName ?? title ?? "トーク"
    }
}

struct ConversationCreateRequest: Codable {
    let kind: String
    let memberIds: [String]
    let title: String?
}

// MARK: - メッセージ

struct ReactionGroup: Codable, Hashable {
    let emoji: String
    var userIds: [String]
}

struct ReplyPreview: Codable, Hashable {
    let id: String
    let senderId: String
    let body: String
}

struct MessageDTO: Codable, Identifiable, Hashable {
    let id: String
    let conversationId: String
    let senderId: String
    var body: String
    var originalBody: String?
    let kind: String
    var replyTo: ReplyPreview?
    var reactions: [ReactionGroup]
    let createdAt: Date
    var isDeleted: Bool
}

struct MessagePage: Codable {
    let messages: [MessageDTO]
    let partnerLastReadAt: Date?
    let hasMore: Bool
}

struct MessageCreateRequest: Codable {
    let clientMessageId: String
    let body: String
    let originalBody: String?
    let kind: String
    let replyToId: String?
}

struct ReactionRequest: Codable {
    let emoji: String
}

struct ReadRequest: Codable {
    var upTo: Date?
}

struct SearchResult: Codable, Identifiable {
    let message: MessageDTO
    let conversationTitle: String?

    var id: String { message.id }
}

// MARK: - スタンプ

struct StickerMeta: Codable, Identifiable, Equatable {
    let id: String
    let createdAt: Date
}

struct StickerUploadRequest: Codable {
    let imageBase64: String
    let contentType: String
}

/// スタンプメッセージの body 表現: "emoji:😂" or "img:<sticker_id>"
enum StickerPayload {
    case emoji(String)
    case image(stickerID: String)

    init?(body: String) {
        if body.hasPrefix("emoji:") {
            self = .emoji(String(body.dropFirst(6)))
        } else if body.hasPrefix("img:") {
            self = .image(stickerID: String(body.dropFirst(4)))
        } else {
            return nil
        }
    }

    var body: String {
        switch self {
        case .emoji(let e): return "emoji:\(e)"
        case .image(let id): return "img:\(id)"
        }
    }
}

/// トーク一覧やリプライ引用でのプレビュー文字列
func kzPreviewText(_ body: String, kind: String) -> String {
    kind == "sticker" ? "スタンプ" : body
}

// MARK: - やわらか変換

struct AnalyzeRequest: Codable {
    let messageId: String
    let conversationId: String
    let text: String
    let tonePreference: String
    let language: String
    let recentMessages: [String]
}

struct AnalyzeResponse: Codable, Identifiable {
    let messageId: String
    let shouldReview: Bool
    let severity: String
    let emotion: String
    let detectedExpressions: [String]
    let originalText: String
    let suggestedText: String
    let reasons: [String]
    let analysisSummary: String
    let engine: String

    var id: String { messageId }
    var isFallback: Bool { engine == "fallback" }
}

// MARK: - WebSocket イベント

enum WSEvent {
    case messageNew(MessageDTO)
    case messageDeleted(conversationId: String, messageId: String)
    case reactionUpdated(conversationId: String, messageId: String, reactions: [ReactionGroup])
    case readUpdated(conversationId: String, userId: String, lastReadAt: Date?)
    case typing(conversationId: String, userId: String, isTyping: Bool)

    static func parse(_ data: Data) -> WSEvent? {
        guard
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = obj["type"] as? String
        else { return nil }

        switch type {
        case "message.new":
            guard
                let messageObj = obj["message"],
                let messageData = try? JSONSerialization.data(withJSONObject: messageObj),
                let message = try? KZJSON.decoder.decode(MessageDTO.self, from: messageData)
            else { return nil }
            return .messageNew(message)

        case "message.deleted":
            guard
                let conversationId = obj["conversation_id"] as? String,
                let messageId = obj["message_id"] as? String
            else { return nil }
            return .messageDeleted(conversationId: conversationId, messageId: messageId)

        case "reaction.updated":
            guard
                let conversationId = obj["conversation_id"] as? String,
                let messageId = obj["message_id"] as? String,
                let reactionsObj = obj["reactions"],
                let reactionsData = try? JSONSerialization.data(withJSONObject: reactionsObj),
                let reactions = try? KZJSON.decoder.decode([ReactionGroup].self, from: reactionsData)
            else { return nil }
            return .reactionUpdated(conversationId: conversationId, messageId: messageId, reactions: reactions)

        case "read.updated":
            guard
                let conversationId = obj["conversation_id"] as? String,
                let userId = obj["user_id"] as? String
            else { return nil }
            let lastReadAt = (obj["last_read_at"] as? String).flatMap {
                KZJSON.isoWithFraction.date(from: $0) ?? KZJSON.iso.date(from: $0)
            }
            return .readUpdated(conversationId: conversationId, userId: userId, lastReadAt: lastReadAt)

        case "typing":
            guard
                let conversationId = obj["conversation_id"] as? String,
                let userId = obj["user_id"] as? String
            else { return nil }
            let isTyping = obj["is_typing"] as? Bool ?? true
            return .typing(conversationId: conversationId, userId: userId, isTyping: isTyping)

        default:
            return nil
        }
    }
}
