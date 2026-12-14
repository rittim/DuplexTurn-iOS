//
//  AudioSessionController.swift
//  VoiceAgentApp
//
//  The app's audio session: how it shares the mic and speaker with the rest of the phone.
//

import AVFAudio
import AVFoundation
import os

// MARK: - AudioSessionController

/// Configures `AVAudioSession` for a two-way voice conversation, and lists and picks microphones.
///
/// - Category `playAndRecord`, mode `voiceChat`: the system's voice processing (echo cancellation, noise suppression,
///   automatic gain) and the Mic Mode picker in Control Center, Voice Isolation included.
/// - `defaultToSpeaker`: the loudspeaker rather than the earpiece when nothing else is connected.
/// - `allowBluetoothHFP`: AirPods and headsets work as both mic and speaker.
///
/// The session is a process-wide singleton and its calls are thread-safe, so this type holds no state of its own.
nonisolated struct AudioSessionController: Sendable {

    private var session: AVAudioSession { .sharedInstance() }

    // MARK: Configuration

    /// Sets the category without activating the session (it doesn't interrupt other audio), so the microphones can
    /// be listed before a conversation starts.
    func prepare() {
        try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
    }

    /// Activates the session for a conversation, on the picked microphone if it's still there.
    ///
    /// Uses `.voiceChat` when hardware voice processing (echo cancellation) is enabled, and `.default`
    /// when it is turned off so iOS doesn't force earpiece routing. In either mode, if iOS still routes
    /// output to the earpiece receiver (no headset/Bluetooth connected), overrides output to the loudspeaker.
    func activate(preferredInputID: String?, voiceProcessing: Bool = true) throws {
        let mode: AVAudioSession.Mode = voiceProcessing ? .voiceChat : .default
        try session.setCategory(.playAndRecord, mode: mode, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try? session.setPreferredIOBufferDuration(0.01)        // 10 ms cycles: mic blocks go up promptly
        try session.setActive(true)
        try? setPreferredInput(id: preferredInputID)
        routeReceiverToSpeakerIfNeeded()
    }

    /// Activates the session for listening to a room (translation): recording only, no voice processing (it would
    /// keep the phone owner's voice and suppress everyone else's), the system's ordinary gain control.
    func activateForListening(preferredInputID: String?) throws {
        try session.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
        try? session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
        try? setPreferredInput(id: preferredInputID)
    }

    /// Releases the session (the mic with it), letting other apps' audio resume.
    func deactivate() {
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            Log.audio.error("audio session didn't deactivate: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Microphones

    /// The microphones on offer.
    func availableInputs() -> [AudioInput] {
        (session.availableInputs ?? []).map(Self.input(from:))
    }

    /// The microphone in use (or the one the system would pick).
    func currentInput() -> AudioInput? {
        session.currentRoute.inputs.first.map(Self.input(from:))
    }

    /// Picks a microphone by id; `nil` (or one that's gone) lets the system choose.
    func setPreferredInput(id: String?) throws {
        let port = id.flatMap { id in session.availableInputs?.first { $0.uid == id } }
        try session.setPreferredInput(port)
        routeReceiverToSpeakerIfNeeded()
    }

    /// iOS `.voiceChat` and explicit built-in mic selection can route output to the earpiece receiver
    /// despite `.defaultToSpeaker`. Switch `.builtInReceiver` to `.speaker` without disturbing headsets.
    private func routeReceiverToSpeakerIfNeeded() {
        let outputs = session.currentRoute.outputs
        if outputs.contains(where: { $0.portType == .builtInReceiver }) {
            try? session.overrideOutputAudioPort(.speaker)
        }
    }

    // MARK: Timing

    /// From a sample leaving the app to it being heard, and from a sound to the app receiving it: what a mic block's
    /// time is corrected by to find what the user was hearing.
    var roundTripLatency: Double {
        session.inputLatency + session.outputLatency + session.ioBufferDuration
    }

    /// From a sample leaving the app to it being heard.
    var outputLatency: Double { session.outputLatency }

    // MARK: Permission

    /// Asks for the microphone (once; later calls return the answer). `false` if it's denied.
    static func requestMicrophoneAccess() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    // MARK: Helpers

    private static func input(from port: AVAudioSessionPortDescription) -> AudioInput {
        let kind: AudioInput.Kind = switch port.portType {
        case .builtInMic: .builtIn
        case .headsetMic: .headset
        case .bluetoothHFP, .bluetoothLE: .bluetooth
        case .usbAudio: .usb
        case .carAudio: .carPlay
        default: .other
        }
        // The built-in mic's port name is an identifier on some systems ("MicrophoneBuiltIn"): say what it is.
        let name = kind == .builtIn ? String(localized: "iPhone Microphone") : port.portName
        return AudioInput(id: port.uid, name: name, kind: kind)
    }
}

// MARK: - Microphone modes

nonisolated extension AudioSessionController {

    /// The mic mode in effect now (it can differ from the user's pick when the route doesn't support it).
    var activeMicrophoneMode: MicrophoneMode {
        MicrophoneMode(rawValue: AVCaptureDevice.activeMicrophoneMode.rawValue) ?? .standard
    }

    /// The mode the user picked in Control Center for this app.
    var preferredMicrophoneMode: MicrophoneMode {
        MicrophoneMode(rawValue: AVCaptureDevice.preferredMicrophoneMode.rawValue) ?? .standard
    }

    /// Opens Control Center's Mic Mode picker. Apps can't set the mode themselves: the user picks it there.
    func showMicrophoneModePicker() {
        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
    }
}
