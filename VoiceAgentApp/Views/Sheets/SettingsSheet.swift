//
//  SettingsSheet.swift
//  VoiceAgentApp
//
//  The look, the server, the microphone, playback, and the small things.
//

import SwiftUI

// MARK: - SettingsSheet

struct SettingsSheet: View {

    @Bindable var root: RootViewModel
    @State private var server: SettingsViewModel

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isEditingAddress: Bool

    init(model: SettingsViewModel, root: RootViewModel) {
        _server = State(initialValue: model)
        self.root = root
    }

    private var settings: AppSettings { root.settings }
    private var conversation: ConversationViewModel { root.conversation }

    var body: some View {
        NavigationStack {
            Form {
                appearanceSection
                serverSection
                microphoneSection
                playbackSection
                behaviourSection
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .toggleStyle(.switch)
            .tint(Theme.accent)                         // the app's white tint would hide a switch's knob
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { done() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDragIndicator(.visible)
        .task { await server.checkServer() }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        Section {
            Picker("Visualizer", selection: Bindable(settings).orbStyle) {
                ForEach(OrbStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.segmented)

            Toggle(isOn: Bindable(settings).showsCaptions) {
                Label("Captions", systemImage: "captions.bubble")
            }
        } header: {
            Text("Appearance")
        } footer: {
            Text("""
                Choose the bottom-edge chromatic voice glow palette. Powered by VoiceGlowKit (Metal).
                """)
        }
    }

    // MARK: Server

    private var serverSection: some View {
        Section {
            TextField("Address", text: $server.address, prompt: Text(verbatim: "http://localhost:8097"))
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($isEditingAddress)
                .onSubmit { Task { await server.checkServer() } }
                .onChange(of: server.address) { if server.check != .idle { Task { await server.checkServer() } } }

            ServerStatusRow(check: server.check)

            Button("Check connection", systemImage: "antenna.radiowaves.left.and.right") {
                Task { await server.checkServer() }
            }
            .disabled(!server.isAddressValid || server.check == .checking)

            if server.address != ServerEndpoint.home.baseURL.absoluteString {
                Button("Reset to default", systemImage: "arrow.counterclockwise") { server.resetToHome() }
            }
        } header: {
            Text("Server")
        } footer: {
            Text("""
                Point this at any DuplexTurn-compatible voice server (LAN IP, localhost in Simulator, or HTTPS). \
                Every mic frame is tagged with the exact reply sample playing on the speaker so DuplexTurn can tell \
                real barge-ins from the agent's own echo.
                """)
        }
    }

    // MARK: Microphone

    private var microphoneSection: some View {
        Section {
            if settings.voiceProcessing {
                Button {
                    conversation.showMicrophoneModes()
                } label: {
                    LabeledContent {
                        Text(conversation.microphoneMode.title)
                    } label: {
                        Label("Mic Mode", systemImage: conversation.microphoneMode.symbolName)
                    }
                }
                .tint(.primary)
            }

            Picker(selection: Binding(get: { settings.microphoneID ?? "" },
                                      set: { conversation.selectInput($0.isEmpty ? nil : $0) })) {
                Text(conversation.currentInput.map { "Default: \($0.name)" } ?? String(localized: "Default mic"))
                    .tag("")
                ForEach(conversation.inputs) { input in
                    Text(input.name).tag(input.id)
                }
            } label: {
                Label("Microphone", systemImage: "mic")
            }

            Toggle(isOn: Bindable(settings).voiceProcessing) {
                Label("Echo cancellation", systemImage: "waveform.badge.mic")
            }
        } header: {
            Text("Microphone")
        } footer: {
            Text("""
                Voice Isolation filters background noise via Control Center's Mic Mode picker (when Echo cancellation \
                is on). You can turn Echo cancellation off to test DuplexTurn's 2-channel echo-proof barge-in directly \
                over speakerphone. Changes apply from the next conversation.
                """)
        }
    }

    // MARK: Playback

    private var playbackSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Start buffer") {
                    Text("\(Int(settings.leadInMilliseconds)) ms")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                Slider(value: Bindable(settings).leadInMilliseconds, in: AppSettings.leadInRange, step: 10)
                    .accessibilityLabel(Text("Start buffer"))
                    .accessibilityValue(Text("\(Int(settings.leadInMilliseconds)) milliseconds"))
            }
        } header: {
            Text("Playback")
        } footer: {
            Text("""
                How much of a reply arrives before it starts playing, so a late chunk isn't heard as a cut-out. \
                250 ms by default.
                """)
        }
    }

    // MARK: Behaviour

    private var behaviourSection: some View {
        Section("While talking") {
            Toggle(isOn: Bindable(settings).keepScreenAwake) {
                Label("Keep the screen on", systemImage: "sun.max")
            }
            Toggle(isOn: Bindable(settings).haptics) {
                Label("Haptics", systemImage: "hand.tap")
            }
        }
    }

    // MARK: About

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: Bundle.main.versionDescription)
            Link(destination: settings.endpoint.baseURL.appending(path: "health")) {
                Label("Open server health", systemImage: "safari")
            }
        } header: {
            Text("About")
        } footer: {
            Text("""
                DuplexTurn iOS reference client (Apache-2.0). Voice visualizer powered by VoiceGlowKit by Jakub \
                Antalik (MIT licence).
                """)
        }
    }

    // MARK: Actions

    private func done() {
        isEditingAddress = false
        if server.save() {
            Task { await root.serverChanged() }
        }
        dismiss()
    }
}

// MARK: - ServerStatusRow

/// Whether the server answered.
private struct ServerStatusRow: View {

    var check: SettingsViewModel.ServerCheck

    var body: some View {
        switch check {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 10) {
                ProgressView()
                Text("Checking…").foregroundStyle(.secondary)
            }
        case .reachable:
            Label {
                Text("Reachable")
            } icon: {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
            }
        case .failed(let reason):
            Label {
                Text(reason).foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - Bundle

private extension Bundle {
    /// "1.0 (1)".
    var versionDescription: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
