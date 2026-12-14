//
//  DuplexTurnSocket.swift
//  VoiceAgentApp
//
//  The conversation's WebSocket to the server.
//

import Foundation
import os
import Synchronization

// MARK: - DuplexTurnSocket

/// One WebSocket connection to the server, delivering every frame in the order it arrived on one serial queue.
///
/// Order matters: an `endpoint` or `barge` message stops playback, and the next binary frame may already be the new
/// reply's first audio. Handling both on the same queue, one after the other, is what keeps the new reply's audio
/// from being cleared with the old.
nonisolated final class DuplexTurnSocket: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {

    // MARK: Types

    enum Event: Sendable {
        case opened
        case text(String)
        case binary(Data)
        /// The connection is over: the server closed it, or it failed (`error`), or never opened.
        case closed(code: Int, error: String?)
    }

    // MARK: Properties

    /// How long to wait for the connection to open before giving up.
    static let connectTimeout: TimeInterval = 10
    /// How often to ping, so a quiet standby keeps the path (and Tailscale's NAT mapping) alive.
    static let pingInterval: TimeInterval = 15

    private let url: URL
    private let onEvent: @Sendable (Event) -> Void
    private let queue = DispatchQueue(label: "duplexturn.socket", qos: .userInteractive)
    private let finished = Atomic<Bool>(false)
    private let opened = Atomic<Bool>(false)

    // Set once in `connect()`, then only read.
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var pinger: (any DispatchSourceTimer)?

    // MARK: Init

    /// - Parameter onEvent: called on the socket's serial queue, in order.
    init(url: URL, onEvent: @escaping @Sendable (Event) -> Void) {
        self.url = url
        self.onEvent = onEvent
        super.init()
    }

    // MARK: Connection

    func connect() {
        let operations = OperationQueue()
        operations.underlyingQueue = queue
        operations.maxConcurrentOperationCount = 1

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 24 * 3600     // a quiet standby isn't a timeout (connectTimeout is)
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: operations)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 4 << 20
        self.session = session
        self.task = task

        task.resume()
        receive(on: task)
        queue.asyncAfter(deadline: .now() + Self.connectTimeout) { [weak self] in
            guard let self, !opened.load(ordering: .acquiring) else { return }
            finish(code: -1, error: "timed out")
        }
        Log.network.info("connecting to \(self.url.host() ?? "?", privacy: .public)")
    }

    /// Closes the connection from this side. No `closed` event follows: the caller knows.
    func close() {
        guard !finished.exchange(true, ordering: .acquiringAndReleasing) else { return }
        tearDown(code: .normalClosure)
    }

    // MARK: Sending

    func send(_ text: String) {
        task?.send(.string(text)) { error in
            if let error { Log.network.debug("send failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func send(_ data: Data) {
        task?.send(.data(data)) { _ in }        // a failure surfaces as the connection closing
    }

    // MARK: Receiving

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, !finished.load(ordering: .acquiring) else { return }
            PlaybackDiagnostics.shared?.received()
            switch result {
            case .success(.string(let text)):
                onEvent(.text(text))
                receive(on: task)
            case .success(.data(let data)):
                onEvent(.binary(data))
                receive(on: task)
            case .success:
                receive(on: task)
            case .failure(let error):
                finish(code: task.closeCode.rawValue, error: task.closeCode == .invalid ? error.localizedDescription : nil)
            }
        }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        guard !finished.load(ordering: .acquiring) else { return }
        opened.store(true, ordering: .releasing)
        startPinging(webSocketTask)
        Log.network.info("connected")
        onEvent(.opened)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish(code: closeCode.rawValue, error: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        finish(code: (task as? URLSessionWebSocketTask)?.closeCode.rawValue ?? -1,
               error: error?.localizedDescription)
    }

    // MARK: Helpers

    private func startPinging(_ task: URLSessionWebSocketTask) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // Diagnostics time a ping every second instead.
        let interval = PlaybackDiagnostics.shared == nil ? Self.pingInterval : 1
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler {
            let sent = ProcessInfo.processInfo.systemUptime
            task.sendPing { error in
                guard error == nil else { return }
                PlaybackDiagnostics.shared?.pinged(ProcessInfo.processInfo.systemUptime - sent)
            }
        }
        timer.resume()
        pinger = timer
    }

    private func finish(code: Int, error: String?) {
        guard !finished.exchange(true, ordering: .acquiringAndReleasing) else { return }
        Log.network.info("closed: code \(code, privacy: .public)\(error.map { ", \($0)" } ?? "", privacy: .public)")
        tearDown(code: .goingAway)
        onEvent(.closed(code: code, error: error))
    }

    private func tearDown(code: URLSessionWebSocketTask.CloseCode) {
        pinger?.cancel()
        task?.cancel(with: code, reason: nil)
        session?.invalidateAndCancel()                     // releases the session's strong hold on its delegate
    }
}
