//
//  ConversationView.swift
//  KadoZero
//
//  トーク画面。
//  - スワイプでリプライ / 長押しでリアクション・取消・コピー
//  - 既読表示 / 入力中インジケータ / 日付セパレータ
//  - 上端で過去メッセージ追加読込
//

import SwiftUI

struct ConversationView: View {
    @State var viewModel: ConversationViewModel
    @FocusState private var inputFocused: Bool
    @State private var showStickerPicker = false

    var body: some View {
        ZStack {
            KZTheme.chatBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                messageList

                if viewModel.partnerIsTyping {
                    HStack {
                        TypingIndicatorBubble()
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                if viewModel.isAnalyzing {
                    IntelligenceThinkingBar()
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                if let reply = viewModel.replyTarget {
                    ReplyComposeBar(
                        senderName: reply.senderID == viewModel.currentUserID ? "自分" : viewModel.partnerName,
                        body: kzPreviewText(reply.body, kind: reply.kind)
                    ) {
                        viewModel.replyTarget = nil
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                ChatInputBar(
                    text: $viewModel.inputText,
                    isSendDisabled: viewModel.isSendDisabled,
                    focus: $inputFocused,
                    onSend: viewModel.sendMessage,
                    onSticker: { showStickerPicker = true }
                )
                .onChange(of: viewModel.inputText) { _, _ in
                    viewModel.inputChanged()
                }
            }
        }
        .animation(.easeInOut(duration: 0.22), value: viewModel.isAnalyzing)
        .animation(.easeInOut(duration: 0.22), value: viewModel.partnerIsTyping)
        .animation(.easeInOut(duration: 0.18), value: viewModel.replyTarget != nil)
        .navigationTitle(viewModel.partnerName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    AvatarView(seed: viewModel.partnerName, displayName: viewModel.partnerName, size: 28)
                    Text(viewModel.partnerName)
                        .font(.system(size: 16, weight: .semibold))
                }
            }
        }
        .task {
            await viewModel.onAppear()
        }
        .onDisappear {
            viewModel.onDisappear()
        }
        .sheet(isPresented: $showStickerPicker) {
            StickerPickerSheet(session: viewModel.session) { payload in
                viewModel.sendSticker(payload)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .alert("エラー", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    // MARK: - メッセージ一覧

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if viewModel.hasMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .task {
                                await viewModel.loadOlder()
                            }
                    }

                    ForEach(Array(viewModel.messages.enumerated()), id: \.element.id) { index, item in
                        if showDateSeparator(at: index) {
                            DateSeparatorChip(label: KZTimeFormat.daySeparator(item.createdAt))
                                .padding(.vertical, 8)
                        }

                        MessageBubbleRow(
                            item: item,
                            isMine: item.senderID == viewModel.currentUserID,
                            isRead: viewModel.isReadByPartner(item),
                            currentUserID: viewModel.currentUserID,
                            partnerName: viewModel.partnerName,
                            session: viewModel.session,
                            onReply: { viewModel.replyTarget = item },
                            onReaction: { emoji in
                                Task { await viewModel.toggleReaction(item, emoji: emoji) }
                            },
                            onUnsend: {
                                Task { await viewModel.unsend(item) }
                            },
                            onRetry: { viewModel.retry(item) }
                        )
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: viewModel.messages.count) { oldCount, newCount in
                guard newCount > oldCount, let lastID = viewModel.messages.last?.id else { return }
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
            .onChange(of: inputFocused) { _, focused in
                guard focused, let lastID = viewModel.messages.last?.id else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
                }
            }
        }
    }

    private func showDateSeparator(at index: Int) -> Bool {
        guard index < viewModel.messages.count else { return false }
        if index == 0 { return true }
        let current = viewModel.messages[index].createdAt
        let previous = viewModel.messages[index - 1].createdAt
        return !Calendar.current.isDate(current, inSameDayAs: previous)
    }
}

// MARK: - バブル行

struct MessageBubbleRow: View {
    let item: MessageItem
    let isMine: Bool
    let isRead: Bool
    let currentUserID: String
    let partnerName: String
    let session: SessionStore
    let onReply: () -> Void
    let onReaction: (String) -> Void
    let onUnsend: () -> Void
    let onRetry: () -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var showOriginal = false

    private var bubbleShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: KZRadius.bubbleBig,
            bottomLeadingRadius: isMine ? KZRadius.bubbleBig : KZRadius.bubbleSmall,
            bottomTrailingRadius: isMine ? KZRadius.bubbleSmall : KZRadius.bubbleBig,
            topTrailingRadius: KZRadius.bubbleBig,
            style: .continuous
        )
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if isMine {
                Spacer(minLength: 48)
                metaColumn
            }

            bubbleContent
                .offset(x: dragOffset)
                .gesture(replyGesture)

            if !isMine {
                metaColumn
                Spacer(minLength: 48)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: バブル本体

    @ViewBuilder
    private var bubbleContent: some View {
        VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
            if item.isDeleted {
                Text(isMine ? "メッセージの送信を取り消しました" : "\(partnerName)がメッセージの送信を取り消しました")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .italic()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(bubbleShape.fill(Color(uiColor: .secondarySystemBackground).opacity(0.6)))
            } else if item.kind == "sticker" {
                // スタンプ: バブル背景なしで大きく表示
                StickerBubbleView(session: session, body: item.body)
                    .opacity(item.state == .sending ? 0.55 : 1)
                    .contextMenu { contextMenuItems }

                if !item.reactions.isEmpty {
                    ReactionChipsView(
                        reactions: item.reactions,
                        currentUserID: currentUserID,
                        onTap: onReaction
                    )
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let reply = item.replyTo {
                        ReplyQuoteView(
                            senderName: reply.senderId == currentUserID ? "自分" : partnerName,
                            body: StickerPayload(body: reply.body) != nil ? "スタンプ" : reply.body,
                            isMine: isMine
                        )
                    }

                    Text(displayText)
                        .font(.system(size: 15))
                        .foregroundStyle(isMine ? .white : .primary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    bubbleShape.fill(
                        isMine
                            ? AnyShapeStyle(KZTheme.meBubbleFill)
                            : AnyShapeStyle(Color(uiColor: .secondarySystemBackground))
                    )
                )
                .auroraBorder(bubbleShape, isActive: item.state == .sending)
                .opacity(item.state == .sending ? 0.75 : 1)
                .shadow(color: Color.black.opacity(0.05), radius: 2, y: 1)
                .contextMenu { contextMenuItems }

                if !item.reactions.isEmpty {
                    ReactionChipsView(
                        reactions: item.reactions,
                        currentUserID: currentUserID,
                        onTap: onReaction
                    )
                }

                if isMine, item.originalBody != nil, !item.isDeleted {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { showOriginal.toggle() }
                    } label: {
                        Label(showOriginal ? "変換後を表示" : "原文を表示", systemImage: "sparkles")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var displayText: String {
        if showOriginal, let original = item.originalBody {
            return original
        }
        return item.body.isEmpty ? " " : item.body
    }

    // MARK: メタ情報 (既読・時刻・失敗)

    @ViewBuilder
    private var metaColumn: some View {
        VStack(alignment: isMine ? .trailing : .leading, spacing: 1) {
            if item.state == .failed {
                Button(action: onRetry) {
                    Label("再送", systemImage: "arrow.clockwise.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(KZTheme.danger)
                }
                .buttonStyle(.plain)
            } else {
                if isMine, isRead {
                    Text("既読")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                if item.state == .sent {
                    Text(KZTimeFormat.time(item.createdAt))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: コンテキストメニュー

    @ViewBuilder
    private var contextMenuItems: some View {
        // リアクション
        ForEach(KZTheme.reactionEmojis, id: \.self) { emoji in
            Button {
                onReaction(emoji)
            } label: {
                Text(emoji)
            }
        }

        Divider()

        Button {
            onReply()
        } label: {
            Label("リプライ", systemImage: "arrowshape.turn.up.left")
        }

        if item.kind != "sticker" {
            Button {
                UIPasteboard.general.string = item.body
            } label: {
                Label("コピー", systemImage: "doc.on.doc")
            }
        }

        if isMine, item.state == .sent,
           item.createdAt > Date().addingTimeInterval(-24 * 3600) {
            Button(role: .destructive) {
                onUnsend()
            } label: {
                Label("送信取消", systemImage: "arrow.uturn.backward")
            }
        }
    }

    // MARK: スワイプでリプライ

    private var replyGesture: some Gesture {
        DragGesture(minimumDistance: 25, coordinateSpace: .local)
            .onChanged { value in
                guard !item.isDeleted, item.state == .sent else { return }
                let translation = value.translation.width
                // 受信は右へ、送信は左へスワイプ
                if !isMine, translation > 0 {
                    dragOffset = min(translation * 0.5, 56)
                } else if isMine, translation < 0 {
                    dragOffset = max(translation * 0.5, -56)
                }
            }
            .onEnded { _ in
                let triggered = abs(dragOffset) > 36
                withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) {
                    dragOffset = 0
                }
                if triggered {
                    let generator = UIImpactFeedbackGenerator(style: .light)
                    generator.impactOccurred()
                    onReply()
                }
            }
    }
}

// MARK: - リプライ引用表示 (バブル内)

struct ReplyQuoteView: View {
    let senderName: String
    let body_: String
    let isMine: Bool

    init(senderName: String, body: String, isMine: Bool) {
        self.senderName = senderName
        self.body_ = body
        self.isMine = isMine
    }

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isMine ? Color.white.opacity(0.7) : KZTheme.brand)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(senderName)
                    .font(.system(size: 11, weight: .semibold))
                Text(body_)
                    .font(.system(size: 11))
                    .lineLimit(2)
            }
            .foregroundStyle(isMine ? Color.white.opacity(0.85) : Color.secondary)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isMine ? Color.white.opacity(0.15) : Color(uiColor: .tertiarySystemBackground))
        )
    }
}

// MARK: - リアクションチップ

struct ReactionChipsView: View {
    let reactions: [ReactionGroup]
    let currentUserID: String
    let onTap: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(reactions, id: \.emoji) { group in
                let isMine = group.userIds.contains(currentUserID)
                Button {
                    onTap(group.emoji)
                } label: {
                    HStack(spacing: 3) {
                        Text(group.emoji)
                            .font(.system(size: 12))
                        if group.userIds.count > 1 {
                            Text("\(group.userIds.count)")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(isMine ? KZTheme.brand.opacity(0.18) : Color(uiColor: .secondarySystemBackground))
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            isMine ? KZTheme.brand.opacity(0.5) : Color.clear,
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - リプライ作成バー (入力欄の上)

struct ReplyComposeBar: View {
    let senderName: String
    let body_: String
    let onCancel: () -> Void

    init(senderName: String, body: String, onCancel: @escaping () -> Void) {
        self.senderName = senderName
        self.body_ = body
        self.onCancel = onCancel
    }

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(KZTheme.brand)
                .frame(width: 3, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(senderName)に返信")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(KZTheme.brandDeep)
                Text(body_)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}

// MARK: - 入力バー

struct ChatInputBar: View {
    @Binding var text: String
    let isSendDisabled: Bool
    var focus: FocusState<Bool>.Binding
    let onSend: () -> Void
    var onSticker: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            HStack(alignment: .bottom, spacing: 6) {
                TextField("メッセージを入力", text: $text, axis: .vertical)
                    .font(.system(size: 15))
                    .lineLimit(1...5)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .focused(focus)

                if let onSticker {
                    Button(action: onSticker) {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 10)
                    .padding(.bottom, 8)
                }
            }
            .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))

            Button(action: onSend) {
                ZStack {
                    Circle()
                        .fill(
                            isSendDisabled
                                ? AnyShapeStyle(Color(uiColor: .systemGray4))
                                : AnyShapeStyle(KZTheme.meBubbleFill)
                        )
                        .frame(width: 36, height: 36)
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .disabled(isSendDisabled)
            .animation(.easeInOut(duration: 0.2), value: isSendDisabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}
