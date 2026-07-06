//
//  FriendsView.swift
//  KadoZero
//
//  友だち一覧。@ハンドルで追加できる (UUID 手入力は不要に)。
//

import SwiftUI

struct FriendListView: View {
    @Bindable var session: SessionStore
    @State private var friends: [FriendSummary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var activeConversation: ConversationSummary?
    @State private var isStartingConversation = false
    @State private var isPresentingAddFriend = false
    @State private var searchText = ""
    @State private var hasLoadedOnce = false

    private var filtered: [FriendSummary] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return friends }
        return friends.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmed)
            || $0.handle.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KZTheme.chatBackground.ignoresSafeArea()

                List {
                    if let me = session.currentUser {
                        Section {
                            HStack(spacing: 14) {
                                AvatarView(seed: me.id, displayName: me.displayName, size: 56)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(me.displayName)
                                        .font(.system(size: 17, weight: .semibold))
                                    Text(me.statusMessage?.isEmpty == false ? me.statusMessage! : me.handle)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 6)
                            .listRowBackground(Color.clear)
                        }
                    }

                    Section {
                        ForEach(filtered) { friend in
                            Button {
                                Task { await startDM(with: friend) }
                            } label: {
                                FriendRow(
                                    displayName: friend.displayName,
                                    handle: friend.handle,
                                    statusMessage: friend.statusMessage
                                )
                            }
                            .listRowBackground(Color.clear)
                            .disabled(isStartingConversation)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    Task { await removeFriend(friendID: friend.id) }
                                } label: {
                                    Label("削除", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        Text("友だち \(friends.count)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .searchable(
                    text: $searchText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "友だちを検索"
                )
            }
            .navigationTitle("友だち")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isPresentingAddFriend = true
                    } label: {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(KZTheme.brandDeep)
                    }
                }
            }
            .overlay {
                if isLoading && friends.isEmpty && !hasLoadedOnce {
                    ProgressView().tint(KZTheme.brandDeep)
                } else if friends.isEmpty && hasLoadedOnce {
                    ContentUnavailableView(
                        "友だちがいません",
                        systemImage: "person.2",
                        description: Text("右上の追加ボタンから @ハンドル で追加できます")
                    )
                }
            }
            .task { await loadFriends() }
            .refreshable { await loadFriends() }
            .navigationDestination(item: $activeConversation) { conversation in
                if let userID = session.currentUserID {
                    ConversationView(
                        viewModel: ConversationViewModel(
                            session: session,
                            conversationID: conversation.id,
                            currentUserID: userID,
                            partnerName: conversation.displayTitle
                        )
                    )
                } else {
                    Text("セッションが無効です")
                }
            }
            .alert("エラー", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .sheet(isPresented: $isPresentingAddFriend) {
                AddFriendSheet(session: session) {
                    Task { await loadFriends() }
                }
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private func loadFriends() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoadedOnce = true
        }
        do {
            friends = try await session.withAuth { token in
                try await session.client.fetchFriends(accessToken: token)
            }
        } catch {
            if !APIClientError.isUnauthorized(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startDM(with friend: FriendSummary) async {
        isStartingConversation = true
        defer { isStartingConversation = false }
        do {
            let conversation = try await session.withAuth { token in
                try await session.client.createConversation(
                    accessToken: token,
                    kind: "dm",
                    memberIDs: [friend.id],
                    title: nil
                )
            }
            activeConversation = conversation
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeFriend(friendID: String) async {
        do {
            try await session.withAuth { token in
                try await session.client.removeFriend(accessToken: token, friendUserID: friendID)
            }
            friends.removeAll { $0.id == friendID }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 友だち追加シート

struct AddFriendSheet: View {
    @Bindable var session: SessionStore
    let onAdded: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var handleInput = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var addedFriend: FriendSummary?

    private var trimmed: String {
        handleInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KZTheme.chatBackground.ignoresSafeArea()

                Form {
                    Section {
                        TextField("@ハンドル（例: @yuto_n）", text: $handleInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { Task { await add() } }
                    } header: {
                        Text("友だちのハンドル")
                    } footer: {
                        Text("相手のプロフィールに表示されている @ から始まるIDです")
                    }

                    if let added = addedFriend {
                        Section {
                            HStack(spacing: 12) {
                                AvatarView(seed: added.handle, displayName: added.displayName, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(added.displayName)
                                        .font(.system(size: 15, weight: .semibold))
                                    Text("追加しました")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(KZTheme.danger)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("友だち追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("閉じる") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await add() }
                    } label: {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text("追加").fontWeight(.semibold)
                        }
                    }
                    .disabled(isSubmitting || trimmed.count < 2)
                }
            }
        }
    }

    private func add() async {
        guard !trimmed.isEmpty else { return }
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let friend = try await session.withAuth { token in
                try await session.client.addFriend(accessToken: token, handle: trimmed)
            }
            addedFriend = friend
            handleInput = ""
            onAdded()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
