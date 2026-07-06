//
//  RealtimeService.swift
//  KadoZero
//
//  WebSocket によるリアルタイム受信。自動再接続 (指数バックオフ) + ping keepalive。
//

import Foundation
import Observation

@MainActor
@Observable
final class RealtimeService {
    private(set) var isConnected = false

    private var task: URLSessionWebSocketTask?
    private var pingTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var shouldRun = false
    private var tokenProvider: (() async -> String?)?
    private var wsBaseURL = ""

    private var handlers: [UUID: (WSEvent) -> Void] = [:]

    // MARK: - 購読

    @discardableResult
    func addHandler(_ handler: @escaping (WSEvent) -> Void) -> UUID {
        let id = UUID()
        handlers[id] = handler
        return id
    }

    func removeHandler(_ id: UUID) {
        handlers[id] = nil
    }

    private func dispatch(_ event: WSEvent) {
        for handler in handlers.values {
            handler(event)
        }
    }

    // MARK: - 接続管理

    func start(wsBaseURL: String, tokenProvider: @escaping () async -> String?) {
        self.wsBaseURL = wsBaseURL
        self.tokenProvider = tokenProvider
        shouldRun = true
        reconnectAttempt = 0
        Task { await connect() }
    }

    func stop() {
        shouldRun = false
        pingTask?.cancel()
        receiveTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        isConnected = false
    }

    /// アプリがフォアグラウンドへ戻った時などに呼ぶ。
    func nudge() {
        guard shouldRun, !isConnected else { return }
        reconnectAttempt = 0
        Task { await connect() }
    }

    /// 入力中通知の送信 (失敗しても無視してよい)
    func sendTyping(conversationID: String, isTyping: Bool) {
        sendJSON(["type": "typing", "conversation_id": conversationID, "is_typing": isTyping])
    }

    /// WS 経由の既読通知
    func sendRead(conversationID: String) {
        sendJSON(["type": "read", "conversation_id": conversationID])
    }

    private func sendJSON(_ obj: [String: Any]) {
        guard let task, isConnected,
              let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8)
        else { return }
        task.send(.string(text)) { _ in }
    }

    private func connect() async {
        guard shouldRun, task == nil || !isConnected else { return }
        guard let token = await tokenProvider?(), !token.isEmpty else { return }

        guard var components = URLComponents(string: wsBaseURL + "/v1/ws") else { return }
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = components.url else { return }

        let newTask = URLSession.shared.webSocketTask(with: url)
        task = newTask
        newTask.resume()
        isConnected = true
        reconnectAttempt = 0

        startPing()
        startReceiving(on: newTask)
    }

    private func startReceiving(on wsTask: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await wsTask.receive()
                    guard let self else { return }
                    switch message {
                    case .string(let text):
                        if let event = WSEvent.parse(Data(text.utf8)) {
                            self.dispatch(event)
                        }
                    case .data(let data):
                        if let event = WSEvent.parse(data) {
                            self.dispatch(event)
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    await self?.handleDisconnect()
                    return
                }
            }
        }
    }

    private func startPing() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard let self, let task = self.task, self.isConnected else { return }
                task.sendPing { [weak self] error in
                    if error != nil {
                        Task { await self?.handleDisconnect() }
                    }
                }
            }
        }
    }

    private func handleDisconnect() async {
        guard shouldRun else { return }
        isConnected = false
        task?.cancel(with: .abnormalClosure, reason: nil)
        task = nil
        pingTask?.cancel()

        // 指数バックオフ: 1, 2, 4, 8... 最大 30 秒
        let delay = min(30.0, pow(2.0, Double(reconnectAttempt)))
        reconnectAttempt += 1
        try? await Task.sleep(for: .seconds(delay))
        guard shouldRun else { return }
        await connect()
    }
}
