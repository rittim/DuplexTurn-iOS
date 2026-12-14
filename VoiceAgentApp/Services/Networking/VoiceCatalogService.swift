//
//  VoiceCatalogService.swift
//  VoiceAgentApp
//
//  The voice list, fetched before a conversation starts.
//

import Foundation

// MARK: - VoiceCatalogLoading

/// Loads the voices a server offers.
nonisolated protocol VoiceCatalogLoading: Sendable {
    func catalog(at endpoint: ServerEndpoint) async throws -> VoiceCatalog
}

// MARK: - VoiceCatalogService

/// `GET /voices`: the picker before Start, so the pick is shown (and remembered) without a conversation. the server
/// rescans its voices on every request, so a voice added on the server shows up on the next load.
nonisolated struct VoiceCatalogService: VoiceCatalogLoading {

    enum LoadError: LocalizedError {
        case status(Int)

        var errorDescription: String? {
            switch self {
            case .status(let code): String(localized: "The server answered \(code).")
            }
        }
    }

    var session: URLSession = .shared

    func catalog(at endpoint: ServerEndpoint) async throws -> VoiceCatalog {
        var request = URLRequest(url: endpoint.voicesURL, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw LoadError.status(http.statusCode) }
        return try JSONDecoder().decode(VoiceCatalog.self, from: data)
    }
}
