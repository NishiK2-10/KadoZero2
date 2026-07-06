//
//  AuthViews.swift
//  KadoZero
//
//  起動画面 / ログイン / 新規登録
//

import SwiftUI

// MARK: - Launch

struct LaunchView: View {
    @Bindable var session: SessionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var animateIn = false

    var body: some View {
        Group {
            switch session.state {
            case .launching:
                ZStack {
                    LinearGradient(
                        colors: [Color("LaunchBackground"), KZTheme.brand],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()

                    VStack(spacing: 22) {
                        KadoZeroMark(size: 140, showAurora: true)
                            .scaleEffect(animateIn ? 1.0 : 0.92)
                            .opacity(animateIn ? 1 : 0)

                        VStack(spacing: 6) {
                            Text("KadoZero")
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                            Text("誰も傷つけない、世界一優しいチャット")
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .opacity(animateIn ? 1 : 0)
                        .offset(y: animateIn ? 0 : 8)
                    }
                }
                .task {
                    withAnimation(.spring(response: 0.6, dampingFraction: 0.85)) {
                        animateIn = true
                    }
                    await session.bootstrap()
                }
            case .unauthenticated:
                LoginView(session: session)
            case .authenticated:
                MainTabView(session: session)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                session.realtime.nudge()
            }
        }
    }
}

// MARK: - Login

struct LoginView: View {
    @Bindable var session: SessionStore
    @State private var email = ""
    @State private var password = ""
    @State private var isSubmitting = false
    @FocusState private var focusedField: Field?

    private enum Field { case email, password }

    private var isDisabled: Bool {
        isSubmitting
        || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || password.isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KZTheme.chatBackground.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 22) {
                        VStack(spacing: 14) {
                            KadoZeroMark(size: 96, showAurora: true)
                                .padding(.top, 28)
                            BrandTitle(size: 32)
                            Text("誰も傷つけない、世界一優しいチャット")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        VStack(spacing: 12) {
                            capsuleField {
                                TextField("メールアドレス", text: $email)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .keyboardType(.emailAddress)
                                    .textContentType(.emailAddress)
                                    .submitLabel(.next)
                                    .focused($focusedField, equals: .email)
                                    .onSubmit { focusedField = .password }
                            }
                            capsuleField {
                                SecureField("パスワード", text: $password)
                                    .textContentType(.password)
                                    .submitLabel(.go)
                                    .focused($focusedField, equals: .password)
                                    .onSubmit { submit() }
                            }
                        }
                        .padding(.horizontal, 8)

                        if let error = session.authErrorMessage {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(KZTheme.danger)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                        }

                        Button(action: submit) {
                            ZStack {
                                Capsule()
                                    .fill(
                                        isDisabled
                                            ? AnyShapeStyle(Color(uiColor: .systemGray4))
                                            : AnyShapeStyle(KZTheme.meBubbleFill)
                                    )
                                    .frame(height: 50)
                                if isSubmitting {
                                    ProgressView().tint(.white)
                                } else {
                                    Text("ログイン")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        .disabled(isDisabled)
                        .padding(.horizontal, 8)

                        HStack {
                            Text("アカウントをお持ちでないですか？")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            NavigationLink("新規登録") {
                                SignUpView(session: session)
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(KZTheme.brandDeep)
                        }
                        .padding(.top, 4)

                        Spacer(minLength: 40)
                    }
                    .padding(.horizontal, 20)
                }
            }
            .navigationBarHidden(true)
        }
    }

    private func submit() {
        guard !isDisabled else { return }
        Task {
            isSubmitting = true
            await session.login(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
            isSubmitting = false
        }
    }

    @ViewBuilder
    private func capsuleField<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
            .overlay(
                Capsule().strokeBorder(Color(uiColor: .systemGray5), lineWidth: 0.5)
            )
    }
}

// MARK: - Sign up

struct SignUpView: View {
    @Bindable var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var displayName = ""
    @State private var handle = ""
    @State private var isSubmitting = false

    private var normalizedHandle: String {
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@") || trimmed.isEmpty { return trimmed }
        return "@\(trimmed)"
    }

    private var passwordHint: String? {
        guard !password.isEmpty else { return nil }
        if password.count < 10 { return "10文字以上必要です (現在\(password.count)文字)" }
        var categories = 0
        if password.rangeOfCharacter(from: .lowercaseLetters) != nil { categories += 1 }
        if password.rangeOfCharacter(from: .uppercaseLetters) != nil { categories += 1 }
        if password.rangeOfCharacter(from: .decimalDigits) != nil { categories += 1 }
        if password.rangeOfCharacter(from: CharacterSet.alphanumerics.inverted) != nil { categories += 1 }
        if categories < 2 { return "英字/数字/記号のうち2種類以上を含めてください" }
        return nil
    }

    private var isDisabled: Bool {
        isSubmitting
        || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || password.count < 10
        || passwordHint != nil
        || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || normalizedHandle.count < 4
    }

    var body: some View {
        ZStack {
            KZTheme.chatBackground.ignoresSafeArea()

            Form {
                Section("基本情報") {
                    TextField("表示名", text: $displayName)
                    TextField("ハンドル（例: @yuto_n）", text: $handle)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("メールアドレス", text: $email)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                    SecureField("パスワード（10文字以上）", text: $password)
                        .textContentType(.newPassword)
                }

                if let hint = passwordHint {
                    Section {
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    Button {
                        Task {
                            isSubmitting = true
                            await session.signup(
                                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                                password: password,
                                displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                                handle: normalizedHandle
                            )
                            isSubmitting = false
                            if session.state == .authenticated { dismiss() }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isSubmitting {
                                ProgressView().tint(.white)
                            } else {
                                Text("新規登録")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                    .listRowBackground(
                        Capsule().fill(
                            isDisabled
                                ? AnyShapeStyle(Color(uiColor: .systemGray4))
                                : AnyShapeStyle(KZTheme.meBubbleFill)
                        )
                    )
                    .disabled(isDisabled)
                }

                if let error = session.authErrorMessage {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(KZTheme.danger)
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle("新規登録")
    }
}
