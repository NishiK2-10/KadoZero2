//
//  SettingsView.swift
//  KadoZero
//
//  設定。プロフィール編集 (表示名 / ステータスメッセージ)、ハンドル共有、ログアウト。
//

import SwiftUI

struct SettingsView: View {
    @Bindable var session: SessionStore
    @State private var isPresentingProfileEditor = false
    @State private var showLogoutConfirm = false

    var body: some View {
        NavigationStack {
            ZStack {
                KZTheme.chatBackground.ignoresSafeArea()

                List {
                    if let me = session.currentUser {
                        Section {
                            VStack(spacing: 12) {
                                AvatarView(seed: me.id, displayName: me.displayName, size: 84)
                                VStack(spacing: 4) {
                                    Text(me.displayName)
                                        .font(.system(size: 20, weight: .bold))
                                    Text(me.handle)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                    if let status = me.statusMessage, !status.isEmpty {
                                        Text(status)
                                            .font(.system(size: 13))
                                            .foregroundStyle(.secondary)
                                            .padding(.top, 2)
                                    }
                                }
                                Button {
                                    isPresentingProfileEditor = true
                                } label: {
                                    Label("プロフィールを編集", systemImage: "pencil")
                                        .font(.system(size: 13, weight: .semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
                                        .foregroundStyle(KZTheme.brandDeep)
                                }
                                .padding(.top, 4)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .listRowBackground(Color.clear)
                        }

                        Section("アカウント") {
                            LabeledContent("メール", value: me.email)
                            LabeledContent("ハンドル") {
                                HStack(spacing: 8) {
                                    Text(me.handle)
                                        .foregroundStyle(.secondary)
                                    Button {
                                        UIPasteboard.general.string = me.handle
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.system(size: 12))
                                            .foregroundStyle(KZTheme.brandDeep)
                                    }
                                }
                            }
                        }

                        Section {
                            ShareLink(item: "KadoZeroで友だち追加してね！ 私のハンドルは \(me.handle) です") {
                                Label("ハンドルを共有して友だちを招待", systemImage: "square.and.arrow.up")
                                    .foregroundStyle(KZTheme.brandDeep)
                            }
                        } footer: {
                            Text("相手はこのハンドルを「友だち追加」に入力するだけで繋がれます")
                        }
                    } else {
                        Section {
                            Text("未ログイン")
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section {
                        Button(role: .destructive) {
                            showLogoutConfirm = true
                        } label: {
                            HStack {
                                Spacer()
                                Text("ログアウト")
                                    .font(.system(size: 15, weight: .semibold))
                                Spacer()
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("設定")
            .confirmationDialog("ログアウトしますか？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
                Button("ログアウト", role: .destructive) {
                    session.logout()
                }
                Button("キャンセル", role: .cancel) {}
            }
            .sheet(isPresented: $isPresentingProfileEditor) {
                if let me = session.currentUser {
                    ProfileEditorView(
                        session: session,
                        initialName: me.displayName,
                        initialStatus: me.statusMessage ?? ""
                    )
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
                }
            }
        }
    }
}

// MARK: - プロフィール編集

struct ProfileEditorView: View {
    @Bindable var session: SessionStore
    let initialName: String
    let initialStatus: String

    @Environment(\.dismiss) private var dismiss
    @State private var nameDraft: String = ""
    @State private var statusDraft: String = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    private var trimmedName: String {
        nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedStatus: String {
        statusDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isDisabled: Bool {
        isSubmitting
        || trimmedName.isEmpty
        || trimmedName.count > 64
        || trimmedStatus.count > 160
        || (trimmedName == initialName && trimmedStatus == initialStatus)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KZTheme.chatBackground.ignoresSafeArea()

                Form {
                    Section {
                        TextField("表示名", text: $nameDraft)
                            .textInputAutocapitalization(.never)
                    } header: {
                        Text("表示名")
                    } footer: {
                        Text("\(trimmedName.count) / 64 文字")
                            .foregroundStyle(trimmedName.count > 64 ? KZTheme.danger : .secondary)
                    }

                    Section {
                        TextField("ステータスメッセージ（任意）", text: $statusDraft, axis: .vertical)
                            .lineLimit(1...3)
                    } header: {
                        Text("ステータスメッセージ")
                    } footer: {
                        Text("\(trimmedStatus.count) / 160 文字")
                            .foregroundStyle(trimmedStatus.count > 160 ? KZTheme.danger : .secondary)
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
            .navigationTitle("プロフィールを編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text("保存").fontWeight(.semibold)
                        }
                    }
                    .disabled(isDisabled)
                }
            }
            .onAppear {
                if nameDraft.isEmpty && statusDraft.isEmpty {
                    nameDraft = initialName
                    statusDraft = initialStatus
                }
            }
        }
    }

    private func save() async {
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await session.updateProfile(
                displayName: trimmedName != initialName ? trimmedName : nil,
                statusMessage: trimmedStatus != initialStatus ? trimmedStatus : nil
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
