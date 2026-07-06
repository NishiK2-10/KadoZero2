//
//  SessionStore.swift
//  KadoZero
//
//  認証状態の一元管理。
//  - トークンは Keychain に永続化 (再起動してもログイン維持)
//  - アクセストークン失効時は自動リフレッシュ → リトライ
//  - ログイン中は WebSocket を常時接続
//

import Foundation
import Observation

@MainActor
@Observable
final class SessionStore {
    enum SessionState: Equatable {
        case launching
        case unauthenticated
        case authenticated
    }

    private(set) var state: SessionState = .launching
    private(set) var currentUser: MeResponse?
    var authErrorMessage: String?

    let client = APIClient()
    let realtime = RealtimeService()

    private var accessToken: String?
    private var refreshToken: String?
    private var refreshTask: Task<String, Error>?
    private let deviceID = KeychainStore.deviceID()

    var currentUserID: String? { currentUser?.id }

    // MARK: - 起動時復元

    func bootstrap() async {
        accessToken = KeychainStore.string(for: .accessToken)
        refreshToken = KeychainStore.string(for: .refreshToken)

        // キャッシュ済みプロフィールがあれば即座に UI を出す (体感速度優先)
        if let profileData = KeychainStore.data(for: .userProfile),
           let cached = try? KZJSON.decoder.decode(MeResponse.self, from: profileData),
           accessToken != nil || refreshToken != nil {
            currentUser = cached
            state = .authenticated
            startRealtime()
            // 裏でトークン検証 + プロフィール最新化
            Task { await refreshProfileInBackground() }
            return
        }

        guard refreshToken != nil else {
            state = .unauthenticated
            return
        }

        do {
            _ = try await validAccessToken(forceRefresh: accessToken == nil)
            let me = try await withAuth { try await self.client.me(accessToken: $0) }
            applyUser(me)
            state = .authenticated
            startRealtime()
        } catch {
            clearLocalSession()
        }
    }

    private func refreshProfileInBackground() async {
        do {
            let me = try await withAuth { try await self.client.me(accessToken: $0) }
            applyUser(me)
        } catch {
            if APIClientError.isUnauthorized(error) {
                clearLocalSession()
            }
            // 通信エラーはキャッシュ表示のまま黙って続行
        }
    }

    // MARK: - 認証操作

    func login(email: String, password: String) async {
        authErrorMessage = nil
        do {
            let result = try await client.login(email: email, password: password, deviceID: deviceID)
            applyAuth(result)
        } catch {
            authErrorMessage = error.localizedDescription
        }
    }

    func signup(email: String, password: String, displayName: String, handle: String) async {
        authErrorMessage = nil
        do {
            let result = try await client.signup(
                email: email, password: password, displayName: displayName, handle: handle, deviceID: deviceID
            )
            applyAuth(result)
        } catch {
            authErrorMessage = error.localizedDescription
        }
    }

    func logout() {
        let token = accessToken
        let refresh = refreshToken
        clearLocalSession()
        // サーバー側の失効はベストエフォート
        if let token {
            let apiClient = client
            Task.detached {
                try? await apiClient.logout(accessToken: token, refreshToken: refresh)
            }
        }
    }

    func updateProfile(displayName: String? = nil, statusMessage: String? = nil) async throws {
        let updated = try await withAuth {
            try await self.client.updateMe(accessToken: $0, displayName: displayName, statusMessage: statusMessage)
        }
        applyUser(updated)
    }

    // MARK: - トークン管理

    /// 認証付き API 呼び出し。401 なら自動でリフレッシュして1回だけリトライ。
    func withAuth<T>(_ operation: @escaping (String) async throws -> T) async throws -> T {
        let token = try await validAccessToken(forceRefresh: false)
        do {
            return try await operation(token)
        } catch where APIClientError.isUnauthorized(error) {
            let newToken = try await validAccessToken(forceRefresh: true)
            return try await operation(newToken)
        }
    }

    private func validAccessToken(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, let accessToken {
            return accessToken
        }

        // 同時要求は単一のリフレッシュに合流させる
        if let existing = refreshTask {
            return try await existing.value
        }
        guard let refreshToken else {
            throw APIClientError.unauthorized
        }

        let task = Task<String, Error> {
            do {
                let result = try await client.refresh(refreshToken: refreshToken, deviceID: deviceID)
                applyAuth(result, keepState: true)
                return result.accessToken
            } catch {
                if APIClientError.isUnauthorized(error) {
                    clearLocalSession()
                }
                throw error
            }
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    // MARK: - 内部処理

    private func applyAuth(_ result: AuthResponse, keepState: Bool = false) {
        accessToken = result.accessToken
        refreshToken = result.refreshToken
        KeychainStore.set(result.accessToken, for: .accessToken)
        KeychainStore.set(result.refreshToken, for: .refreshToken)
        applyUser(result.user)
        if !keepState {
            state = .authenticated
            startRealtime()
        }
    }

    private func applyUser(_ user: MeResponse) {
        currentUser = user
        if let data = try? KZJSON.encoder.encode(user) {
            KeychainStore.set(data, for: .userProfile)
        }
    }

    private func clearLocalSession() {
        realtime.stop()
        accessToken = nil
        refreshToken = nil
        currentUser = nil
        refreshTask?.cancel()
        refreshTask = nil
        KeychainStore.clearSession()
        state = .unauthenticated
    }

    private func startRealtime() {
        realtime.start(wsBaseURL: client.webSocketBaseURL) { [weak self] in
            guard let self else { return nil }
            return try? await self.validAccessToken(forceRefresh: false)
        }
    }
}
