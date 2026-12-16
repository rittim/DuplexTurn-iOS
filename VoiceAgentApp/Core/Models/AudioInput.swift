//
//  AudioInput.swift
//  VoiceAgentApp
//
//  Microphones, and the microphone modes iOS offers to voice apps.
//

import Foundation

// MARK: - AudioInput

/// A microphone the system offers: the built-in mic, a headset, AirPods, a USB interface.
nonisolated struct AudioInput: Hashable, Sendable, Identifiable {

    /// The kind of microphone, for its icon.
    enum Kind: Sendable {
        case builtIn, headset, bluetooth, usb, carPlay, other
    }

    /// The port's unique id (`AVAudioSessionPortDescription.uid`).
    let id: String
    let name: String
    let kind: Kind

    /// The SF Symbol for this kind of microphone.
    var symbolName: String {
        switch kind {
        case .builtIn: "iphone"
        case .headset: "headphones"
        case .bluetooth: "airpods"
        case .usb: "cable.connector"
        case .carPlay: "car"
        case .other: "mic"
        }
    }
}

// MARK: - MicrophoneMode

/// The system's microphone mode for voice apps, picked by the user in Control Center (Mic Mode).
///
/// Apps can't set it: they can read it and open the picker. **Voice Isolation** filters out everything but the
/// user's voice (a good pick in a noisy room); **Wide Spectrum** keeps the whole room; **Standard** is the default.
/// It applies to apps that use the system's voice processing, which this one does.
nonisolated enum MicrophoneMode: Int, Sendable, CaseIterable {
    case standard
    case wideSpectrum
    case voiceIsolation

    var title: String {
        switch self {
        case .standard: String(localized: "Standard")
        case .wideSpectrum: String(localized: "Wide Spectrum")
        case .voiceIsolation: String(localized: "Voice Isolation")
        }
    }

    var symbolName: String {
        switch self {
        case .standard: "mic"
        case .wideSpectrum: "waveform.and.mic"
        case .voiceIsolation: "person.wave.2.fill"
        }
    }

    var detail: String {
        switch self {
        case .standard: String(localized: "The system's usual voice processing.")
        case .wideSpectrum: String(localized: "Keeps the whole room: everyone and everything near the phone.")
        case .voiceIsolation: String(localized: "Filters out background noise so only your voice reaches DuplexTurn.")
        }
    }
}
