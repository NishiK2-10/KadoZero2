//
//  KadoZeroTests.swift
//  KadoZeroTests
//

import Foundation
import Testing
@testable import KadoZero

struct WSEventParsingTests {

    @Test func messageNewイベントを解析できる() throws {
        let json = """
        {
          "type": "message.new",
          "message": {
            "id": "m1",
            "conversation_id": "c1",
            "sender_id": "u1",
            "body": "こんにちは",
            "original_body": null,
            "kind": "text",
            "reply_to": null,
            "reactions": [],
            "created_at": "2026-07-06T10:00:00+00:00",
            "is_deleted": false
          }
        }
        """
        let event = WSEvent.parse(Data(json.utf8))
        guard case .messageNew(let dto)? = event else {
            Issue.record("messageNew として解析されるべき")
            return
        }
        #expect(dto.id == "m1")
        #expect(dto.body == "こんにちは")
        #expect(dto.isDeleted == false)
    }

    @Test func reactionUpdatedイベントを解析できる() throws {
        let json = """
        {
          "type": "reaction.updated",
          "conversation_id": "c1",
          "message_id": "m1",
          "reactions": [{"emoji": "❤️", "user_ids": ["u1", "u2"]}]
        }
        """
        let event = WSEvent.parse(Data(json.utf8))
        guard case .reactionUpdated(_, let messageId, let reactions)? = event else {
            Issue.record("reactionUpdated として解析されるべき")
            return
        }
        #expect(messageId == "m1")
        #expect(reactions.first?.emoji == "❤️")
        #expect(reactions.first?.userIds.count == 2)
    }

    @Test func 不明なイベントはnilを返す() {
        let json = #"{"type": "unknown.event"}"#
        #expect(WSEvent.parse(Data(json.utf8)) == nil)
    }

    @Test func typingイベントを解析できる() {
        let json = """
        {"type": "typing", "conversation_id": "c1", "user_id": "u2", "is_typing": true}
        """
        let event = WSEvent.parse(Data(json.utf8))
        guard case .typing(let convId, let userId, let isTyping)? = event else {
            Issue.record("typing として解析されるべき")
            return
        }
        #expect(convId == "c1")
        #expect(userId == "u2")
        #expect(isTyping)
    }
}

struct MessageDTODecodingTests {

    @Test func snakeCaseのJSONをデコードできる() throws {
        let json = """
        {
          "id": "m1",
          "conversation_id": "c1",
          "sender_id": "u1",
          "body": "テスト",
          "original_body": "原文",
          "kind": "text",
          "reply_to": {"id": "m0", "sender_id": "u2", "body": "元メッセージ"},
          "reactions": [{"emoji": "👍", "user_ids": ["u2"]}],
          "created_at": "2026-07-06T09:30:00.123+00:00",
          "is_deleted": false
        }
        """
        let dto = try KZJSON.decoder.decode(MessageDTO.self, from: Data(json.utf8))
        #expect(dto.originalBody == "原文")
        #expect(dto.replyTo?.body == "元メッセージ")
        #expect(dto.reactions.first?.emoji == "👍")
    }
}

@MainActor
struct MessageItemTests {

    @Test func ローカルメッセージは送信中状態で作られる() {
        let item = MessageItem(localID: "local-1", senderID: "me", body: "やあ", replyTo: nil)
        #expect(item.state == .sending)
        #expect(item.serverID == nil)
    }
}
