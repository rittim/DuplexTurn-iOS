//
//  SettingsViewModel.swift
//  VoiceAgentApp
//
//  The settings screen's server field: editing, checking and saving the address.
//

import Foundation
import Observation

// MARK: - SettingsViewModel

/// Edits the server's address as a draft, checks it answers (`GET /voices`), and saves it.
@Observable
final class SettingsViewModel {

    // MARK: Types

    enum ServerCheck: Equatable {
        case idle
        case checking
        case reachable
        case failed(String)
    }

    // MARK: State

    let settings: AppSettings
    /// The address being edited.
    var address: String
    private(set) var check = ServerCheck.idle

    @ObservationIgnored private let loader: any VoiceCatalogLoading

    // MARK: Init

    init(settings: AppSettings, loader: any VoiceCatalogLoading = VoiceCatalogService()) {
        self.settings = settings
        self.loader = loader
        self.address = settings.serverAddress
    }

    // MARK: Derived

    /// The draft, parsed; `nil` if it isn't an address.
    var endpoint: ServerEndpoint? { ServerEndpoint(string: address) }

    var isAddressValid: Bool { endpoint != nil }

    /// The draft differs from the saved address.
    var hasChanges: Bool { endpoint?.baseURL.absoluteString != settings.endpoint.baseURL.absoluteString }

    // MARK: Intents

    /// Checks the draft's server answers (`GET /voices`; the reply's content isn't used).
    func checkServer() async {
        guard let endpoint else {
            check = .failed(String(localized: "That isn't an address."))
            return
        }
        check = .checking
        do {
            _ = try await loader.catalog(at: endpoint)
            check = .reachable
        } catch {
            check = .failed(error.localizedDescription)
        }
    }

    /// Saves the draft (normalised). Returns whether the server changed.
    @discardableResult
    func save() -> Bool {
        guard let endpoint, hasChanges else { return false }
        settings.serverAddress = endpoint.baseURL.absoluteString
        address = settings.serverAddress
        return true
    }

    /// Back to the home server.
    func resetToHome() {
        address = ServerEndpoint.home.baseURL.absoluteString
        check = .idle
    }
}
