//
//  ConversationViewModel.swift
//  KadoZero
//
//  会話画面のロジック。
//  - 楽観的送信: 送信タップ即バブル表示 → AI 変換 → 確定
//  - WebSocket 購読: 新着 / 取消 / リアクション / 既読 / 入力中
//  - 上スクロールで過去メッセージを追加読込
//

import Foundation
import Observation

/// 画面表示用のメッセージ。サーバー確定分 + 送信中のローカル分を統合。
struct MessageItem: Identifiable, Equatable {
    enum State: Equatable {
        case sending      // AI 変換中 or 送信中
        case sent         // サーバー確定
        case failed       // 送信失敗 (タップで再送)
    }

    let id: String
    var serverID: String?
    let senderID: String
    var body: String
    var originalBody: String?
    let kind: String
    var replyTo: ReplyPreview?
    var reactions: [ReactionGroup]
    var createdAt: Date
    var state: State
    var isDeleted: Bool

    init(dto: MessageDTO) {
        self.id = dto.id
        self.serverID = dto.id
        self.senderID = dto.senderId
        self.body = dto.body
        self.originalBody = dto.originalBody
        self.kind = dto.kind
        self.replyTo = dto.replyTo
        self.reactions = dto.reactions
        self.createdAt = dto.createdAt
        self.state = .sent
        self.isDeleted = dto.isDeleted
    }

    init(localID: String, senderID: String, body: String, replyTo: ReplyPreview?, kind: String = "text") {
        self.id = localID
        self.serverID = nil
        self.senderID = senderID
        self.body = body
        self.originalBody = nil
        self.kind = kind
        self.replyTo = replyTo
        self.reactions = []
        self.createdAt = Date()
        self.state = .sending
        self.isDeleted = false
    }
}

@MainActor
@Observable
final class ConversationViewModel {
    var inputText = ""
    private(set) var messages: [MessageItem] = []
    private(set) var isAnalyzing = false
    private(set) var isLoadingOlder = false
    private(set) var hasMore = false
    private(set) var partnerLastReadAt: Date?
    private(set) var partnerIsTyping = false
    var replyTarget: MessageItem?
    var errorMessage: String?

    let conversationID: String
    let currentUserID: String
    let partnerName: String

    let session: SessionStore
    private var wsHandlerID: UUID?
    private var typingResetTask: Task<Void, Never>?
    private var lastTypingSentAt: Date = .distantPast
    private var pendingOriginalTexts: [String: String] = [:]  // localID -> 原文 (再送用)

    init(session: SessionStore, conversationID: String, currentUserID: String, partnerName: String) {
        self.session = session
        self.conversationID = conversationID
        self.currentUserID = currentUserID
        self.partnerName = partnerName
    }

    var isSendDisabled: Bool {
        inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 自分の最後の送信済みメッセージが既読か
    func isReadByPartner(_ item: MessageItem) -> Bool {
        guard item.senderID == currentUserID, item.state == .sent else { return false }
        guard let readAt = partnerLastReadAt else { return false }
        return item.createdAt <= readAt
    }

    // MARK: - ライフサイクル

    func onAppear() async {
        subscribeRealtime()
        await loadInitial()
        markRead()
    }

    func onDisappear() {
        if let id = wsHandlerID {
            session.realtime.removeHandler(id)
            wsHandlerID = nil
        }
        typingResetTask?.cancel()
        sendTyping(false)
    }

    private func subscribeRealtime() {
        guard wsHandlerID == nil else { return }
        wsHandlerID = session.realtime.addHandler { [weak self] event in
            self?.handle(event)
        }
    }

    private func handle(_ event: WSEvent) {
        switch event {
        case .messageNew(let dto):
            guard dto.conversationId == conversationID else { return }
            // 自分の送信の echo は clientMessageID 置換で処理済みのことが多い
            if !messages.contains(where: { $0.serverID == dto.id }) {
                messages.append(MessageItem(dto: dto))
                messages.sort { $0.createdAt < $1.createdAt }
                if dto.senderId != currentUserID {
                    partnerIsTyping = false
                    markRead()
                }
            }

        case .messageDeleted(let convID, let messageID):
            guard convID == conversationID else { return }
            if let index = messages.firstIndex(where: { $0.serverID == messageID }) {
                messages[index].isDeleted = true
                messages[index].body = ""
                messages[index].reactions = []
            }

        case .reactionUpdated(let convID, let messageID, let reactions):
            guard convID == conversationID else { return }
            if let index = messages.firstIndex(where: { $0.serverID == messageID }) {
                messages[index].reactions = reactions
            }

        case .readUpdated(let convID, let userID, let lastReadAt):
            guard convID == conversationID, userID != currentUserID else { return }
            partnerLastReadAt = lastReadAt

        case .typing(let convID, let userID, let isTyping):
            guard convID == conversationID, userID != currentUserID else { return }
            partnerIsTyping = isTyping
            typingResetTask?.cancel()
            if isTyping {
                typingResetTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    if !Task.isCancelled { self?.partnerIsTyping = false }
                }
            }
        }
    }

    // MARK: - 読み込み

    private func loadInitial() async {
        do {
            let page = try await session.withAuth { [self] token in
                try await session.client.fetchMessages(
                    accessToken: token, conversationID: conversationID
                )
            }
            messages = page.messages.map(MessageItem.init(dto:))
            partnerLastReadAt = page.partnerLastReadAt
            hasMore = page.hasMore
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadOlder() async {
        guard hasMore, !isLoadingOlder else { return }
        guard let oldest = messages.first(where: { $0.serverID != nil }) else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await session.withAuth { [self] token in
                try await session.client.fetchMessages(
                    accessToken: token, conversationID: conversationID, beforeID: oldest.serverID
                )
            }
            let existingIDs = Set(messages.compactMap(\.serverID))
            let older = page.messages
                .filter { !existingIDs.contains($0.id) }
                .map(MessageItem.init(dto:))
            messages.insert(contentsOf: older, at: 0)
            hasMore = page.hasMore
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - 送信

    func sendMessage() {
        let original = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return }
        inputText = ""
        errorMessage = nil
        sendTyping(false)

        let localID = "local-" + UUID().uuidString
        let reply = replyTarget.flatMap { target -> ReplyPreview? in
            guard let serverID = target.serverID else { return nil }
            return ReplyPreview(id: serverID, senderId: target.senderID, body: target.body)
        }
        replyTarget = nil

        pendingOriginalTexts[localID] = original
        messages.append(
            MessageItem(localID: localID, senderID: currentUserID, body: original, replyTo: reply)
        )

        Task { await analyzeAndSend(originalText: original, localID: localID, reply: reply) }
    }

    /// スタンプ送信 (AI変換なし・即時)
    func sendSticker(_ payload: StickerPayload) {
        errorMessage = nil
        let localID = "local-" + UUID().uuidString
        messages.append(
            MessageItem(
                localID: localID,
                senderID: currentUserID,
                body: payload.body,
                replyTo: nil,
                kind: "sticker"
            )
        )
        Task {
            do {
                let sent = try await session.withAuth { [self] token in
                    try await session.client.sendMessage(
                        accessToken: token,
                        conversationID: conversationID,
                        clientMessageID: localID.replacingOccurrences(of: "local-", with: ""),
                        body: payload.body,
                        originalBody: nil,
                        replyToID: nil,
                        kind: "sticker"
                    )
                }
                if let dupIndex = messages.firstIndex(where: { $0.serverID == sent.id && $0.id != localID }) {
                    messages.remove(at: dupIndex)
                }
                if let index = messages.firstIndex(where: { $0.id == localID }) {
                    messages[index] = MessageItem(dto: sent)
                }
            } catch {
                errorMessage = error.localizedDescription
                if let index = messages.firstIndex(where: { $0.id == localID }) {
                    messages[index].state = .failed
                }
            }
        }
    }

    func retry(_ item: MessageItem) {
        guard item.state == .failed else { return }
        if item.kind == "sticker", let payload = StickerPayload(body: item.body) {
            messages.removeAll { $0.id == item.id }
            sendSticker(payload)
            return
        }
        guard let original = pendingOriginalTexts[item.id] else { return }
        if let index = messages.firstIndex(where: { $0.id == item.id }) {
            messages[index].state = .sending
        }
        Task { await analyzeAndSend(originalText: original, localID: item.id, reply: item.replyTo) }
    }

    private func analyzeAndSend(originalText: String, localID: String, reply: ReplyPreview?) async {
        isAnalyzing = true
        defer { isAnalyzing = false }

        // 1. AI 変換 (失敗してもサーバー側フォールバックが受け止める。
        //    analyze 自体が通らない場合は原文のまま送る)
        var converted = originalText
        var didConvert = false
        do {
            let recent = Array(messages.suffix(6).map(\.body))
            let analyzed = try await session.withAuth { [self] token in
                try await session.client.analyzeMessage(
                    accessToken: token,
                    conversationID: conversationID,
                    text: originalText,
                    recentMessages: recent
                )
            }
            converted = analyzed.suggestedText
            didConvert = converted != originalText
        } catch {
            // 変換不可でも送信は続行 (原文のまま)
        }

        // 2. 本送信
        do {
            let sent = try await session.withAuth { [self] token in
                try await session.client.sendMessage(
                    accessToken: token,
                    conversationID: conversationID,
                    clientMessageID: localID.replacingOccurrences(of: "local-", with: ""),
                    body: converted,
                    originalBody: didConvert ? originalText : nil,
                    replyToID: reply?.id
                )
            }
            pendingOriginalTexts[localID] = nil
            // WS echo で同じメッセージが既に届いていたら重複を除去
            if let dupIndex = messages.firstIndex(where: { $0.serverID == sent.id && $0.id != localID }) {
                messages.remove(at: dupIndex)
            }
            if let index = messages.firstIndex(where: { $0.id == localID }) {
                messages[index] = MessageItem(dto: sent)
            }
        } catch {
            errorMessage = error.localizedDescription
            if let index = messages.firstIndex(where: { $0.id == localID }) {
                messages[index].state = .failed
            }
        }
    }

    // MARK: - 操作

    func unsend(_ item: MessageItem) async {
        guard let serverID = item.serverID else { return }
        do {
            try await session.withAuth { [self] token in
                try await session.client.unsendMessage(accessToken: token, messageID: serverID)
            }
            if let index = messages.firstIndex(where: { $0.id == item.id }) {
                messages[index].isDeleted = true
                messages[index].body = ""
                messages[index].reactions = []
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleReaction(_ item: MessageItem, emoji: String) async {
        guard let serverID = item.serverID else { return }
        let mine = item.reactions.first { $0.userIds.contains(currentUserID) }
        do {
            if mine?.emoji == emoji {
                try await session.withAuth { [self] token in
                    try await session.client.removeReaction(accessToken: token, messageID: serverID)
                }
            } else {
                try await session.withAuth { [self] token in
                    try await session.client.setReaction(accessToken: token, messageID: serverID, emoji: emoji)
                }
            }
            // 表示は WS の reaction.updated で同期されるが、即時反映もしておく
            if let index = messages.firstIndex(where: { $0.id == item.id }) {
                var reactions = messages[index].reactions
                for i in reactions.indices {
                    reactions[i].userIds.removeAll { $0 == currentUserID }
                }
                reactions.removeAll { $0.userIds.isEmpty }
                if mine?.emoji != emoji {
                    if let i = reactions.firstIndex(where: { $0.emoji == emoji }) {
                        reactions[i].userIds.append(currentUserID)
                    } else {
                        reactions.append(ReactionGroup(emoji: emoji, userIds: [currentUserID]))
                    }
                }
                messages[index].reactions = reactions
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func markRead() {
        if session.realtime.isConnected {
            session.realtime.sendRead(conversationID: conversationID)
        } else {
            Task {
                try? await session.withAuth { [self] token in
                    try await session.client.markRead(accessToken: token, conversationID: conversationID)
                }
            }
        }
    }

    /// 入力欄の変化に応じて typing を送る (2秒スロットル)
    func inputChanged() {
        let now = Date()
        guard now.timeIntervalSince(lastTypingSentAt) > 2 else { return }
        lastTypingSentAt = now
        sendTyping(!inputText.isEmpty)
    }

    private func sendTyping(_ isTyping: Bool) {
        session.realtime.sendTyping(conversationID: conversationID, isTyping: isTyping)
    }
}
