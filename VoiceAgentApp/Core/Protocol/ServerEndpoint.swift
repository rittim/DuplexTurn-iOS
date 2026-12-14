//
//  ServerEndpoint.swift
//  VoiceAgentApp
//
//  Where Nova's server lives, and the routes the app talks to on it.
//

import Foundation

// MARK: - ServerEndpoint

/// The address of the DuplexTurn voice server, normalised from whatever the user typed.
///
/// Any compatible server exposes two routes on one origin: `GET /voices` (the voice list) and the conversation's
/// WebSocket at `/ws`. The app derives both from this base URL, so `http://localhost:8097`,
/// `http://localhost:8097/`, and `ws://localhost:8097/ws` all mean the same server.
nonisolated struct ServerEndpoint: Hashable, Sendable {

    // MARK: Defaults

    /// The default local development server (`server/voice_assistant_server.py` on port 8097).
    static let home = ServerEndpoint(string: "http://localhost:8097")!

    // MARK: Properties

    /// `http(s)://host[:port][/prefix]`, with no trailing slash.
    let baseURL: URL

    // MARK: Init

    /// Parses an address the way a person would type it. A missing scheme means `https`, `ws(s)` is read as
    /// `http(s)`, and a trailing `/ws` (the WebSocket's own path) is dropped. Returns `nil` for anything without a host.
    init?(string raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }

        guard var components = URLComponents(string: text),
              let host = components.host, !host.isEmpty else { return nil }

        switch components.scheme?.lowercased() {
        case "https", "wss": components.scheme = "https"
        case "http", "ws": components.scheme = "http"
        default: return nil
        }

        // Keep a path prefix (a reverse proxy may mount the server under one), minus the routes the app appends itself.
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/ws") { path.removeLast(3) }
        components.path = path
        components.query = nil
        components.fragment = nil

        guard let url = components.url else { return nil }
        self.baseURL = url
    }

    // MARK: Routes

    /// The conversation's WebSocket: `wss://host/ws` (or `ws://` for a plain-http server).
    var webSocketURL: URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.scheme = isSecure ? "wss" : "ws"
        components.path += "/ws"
        return components.url!
    }

    /// The voice list: `GET /voices` returns the voices, the server's default, and each voice's character label.
    var voicesURL: URL { baseURL.appending(path: "voices") }

    // MARK: Presentation

    /// Whether the connection is encrypted.
    var isSecure: Bool { baseURL.scheme == "https" }

    /// The address as the settings screen shows it: `localhost:8097`.
    var displayName: String {
        let host = baseURL.host() ?? baseURL.absoluteString
        let port = baseURL.port.map { ":\($0)" } ?? ""
        return host + port + baseURL.path()
    }
}
