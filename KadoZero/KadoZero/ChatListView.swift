//
//  ChatListView.swift
//  KadoZero
//
//  トーク一覧。WebSocket で新着を即時反映し、未読バッジ / タイムスタンプを表示。
//  検索バーはローカル絞り込み + サーバー全文検索の両対応。
//

import SwiftUI

struct ChatListView: View {
    @Bindable var session: SessionStore
    @State private var conversations: [ConversationSummary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var searchResults: [SearchResult] = []
    @State private var searchTask: Task<Void, Never>?
    @State private var wsHandlerID: UUID?
    @State private var hasLoadedOnce = false

    private var filtered: [ConversationSummary] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return conversations }
        return conversations.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(trimmed)
            || ($0.lastMessage ?? "").localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KZTheme.chatBackground.ignoresSafeArea()

                List {
                    Section {
                        ForEach(filtered) { conversation in
                            NavigationLink(value: conversation) {
                                ChatListRow(
                                    title: conversation.displayTitle,
                                    subtitle: conversation.lastMessage ?? "メッセージはまだありません",
                                    timestamp: conversation.lastMessageAt.map(KZTimeFormat.listStamp),
                                    unreadCount: conversation.unreadCount
                                )
                            }
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    Task { await hideConversation(conversationID: conversation.id) }
                                } label: {
                                    Label("削除", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        if !filtered.isEmpty {
                            Text("トーク")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if isSearching, !searchResults.isEmpty {
                        Section {
                            ForEach(searchResults) { result in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(result.conversationTitle ?? "トーク")
                                            .font(.system(size: 13, weight: .semibold))
                                        Spacer()
                                        Text(KZTimeFormat.listStamp(result.message.createdAt))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(result.message.body)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .padding(.vertical, 2)
                                .listRowBackground(Color.clear)
                            }
                        } header: {
                            Text("メッセージ検索結果")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .searchable(
                    text: $searchText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "トーク・メッセージを検索"
                )
                .onChange(of: searchText) { _, newValue in
                    scheduleServerSearch(newValue)
                }
            }
            .navigationTitle("トーク")
            .navigationDestination(for: ConversationSummary.self) { conversation in
                conversationDestination(conversation)
            }
            .overlay {
                if isLoading && conversations.isEmpty && !hasLoadedOnce {
                    ProgressView().tint(KZTheme.brandDeep)
                } else if conversations.isEmpty && hasLoadedOnce && !isSearching {
                    ContentUnavailableView(
                        "トークがありません",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("友だちタブから新しいトークを始めましょう")
                    )
                }
            }
            .task {
                subscribeRealtime()
                await reload()
            }
            .refreshable { await reload() }
            .alert("エラー", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    @ViewBuilder
    private func conversationDestination(_ conversation: ConversationSummary) -> some View {
        if let userID = session.currentUserID {
            ConversationView(
                viewModel: ConversationViewModel(
                    session: session,
                    conversationID: conversation.id,
                    currentUserID: userID,
                    partnerName: conversation.displayTitle
                )
            )
            .onDisappear {
                // トークから戻ったら未読をローカルで消す
                if let index = conversations.firstIndex(where: { $0.id == conversation.id }) {
                    conversations[index].unreadCount = 0
                }
            }
        } else {
            Text("セッションが無効です")
        }
    }

    // MARK: - リアルタイム反映

    private func subscribeRealtime() {
        guard wsHandlerID == nil else { return }
        wsHandlerID = session.realtime.addHandler { event in
            switch event {
            case .messageNew(let dto):
                if let index = conversations.firstIndex(where: { $0.id == dto.conversationId }) {
                    var conv = conversations[index]
                    conv.lastMessage = dto.kind == "sticker" ? "スタンプを送信しました" : dto.body
                    conv.lastMessageAt = dto.createdAt
                    if dto.senderId != session.currentUserID {
                        conv.unreadCount += 1
                    }
                    conversations.remove(at: index)
                    conversations.insert(conv, at: 0)
                } else {
                    // 新しい会話 → 一覧を再取得
                    Task { await reload() }
                }
            case .messageDeleted:
                Task { await reload() }
            case .readUpdated(let convID, let userID, _):
                if userID == session.currentUserID,
                   let index = conversations.firstIndex(where: { $0.id == convID }) {
                    conversations[index].unreadCount = 0
                }
            default:
                break
            }
        }
    }

    // MARK: - データ取得

    private func reload() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoadedOnce = true
        }
        do {
            conversations = try await session.withAuth { token in
                try await session.client.fetchConversations(accessToken: token)
            }
        } catch {
            if !APIClientError.isUnauthorized(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func hideConversation(conversationID: String) async {
        do {
            try await session.withAuth { token in
                try await session.client.hideConversation(accessToken: token, conversationID: conversationID)
            }
            conversations.removeAll { $0.id == conversationID }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func scheduleServerSearch(_ query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            searchResults = []
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(350))  // デバウンス
            guard !Task.isCancelled else { return }
            do {
                let results = try await session.withAuth { token in
                    try await session.client.searchMessages(accessToken: token, query: trimmed)
                }
                if !Task.isCancelled {
                    searchResults = results
                }
            } catch {
                // 検索失敗は静かに無視
            }
        }
    }
}
