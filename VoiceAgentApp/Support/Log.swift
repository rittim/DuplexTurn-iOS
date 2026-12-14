//
//  Log.swift
//  VoiceAgentApp
//
//  Unified logging, one category per layer.
//

import os

// MARK: - Log

/// The app's loggers. As on the server, nothing anyone says is ever logged: only events, timings and sizes.
nonisolated enum Log {
    private static let subsystem = "duplexturn.voiceagent"

    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let conversation = Logger(subsystem: subsystem, category: "conversation")
}
