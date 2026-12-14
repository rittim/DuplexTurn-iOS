//
//  PlaybackDiagnostics.swift
//  VoiceAgentApp
//
//  A timing log for tracing playback cut-outs on a real phone (debug builds, `-DuplexTurnDiagnostics YES`).
//

import Foundation
import Synchronization

// MARK: - PlaybackDiagnostics

/// Writes what reply playback depends on to `Documents/diagnostics/<start>.log`, so a conversation's cut-outs can be
/// traced afterwards to chunks arriving late (the network, or the server making audio slower than real time), the
/// audio thread falling behind (CPU), or the phone throttling (heat). Counts and timings only: never audio or words.
///
/// ```text
/// 12.345 chunk 3 +4800 at 0, buffered 0 ms, 41 ms after the last, lead-in 250 ms   a reply chunk arrived
/// 14.020 dry 3 at 96000, lead-in 250 ms                                            the queue ran dry mid-reply
/// 13.000 sample ping 18 ms, gap 95 ms, 13 msgs, render 1.00, pump 12 ms, main 3 ms, cpu 31%, buffered 812 ms, …
/// 13.002 msg endpoint                                                              turn-taking messages, by type
/// ```
///
/// A sample's `gap` is the longest wait between two socket messages that second: the server sends `state` every 80 ms, so a
/// gap well over that means the network held messages up. `render` is the frames the audio thread was asked for over
/// real time (1.00 when it keeps time), `pump` the longest gap between pipeline cycles (10 ms when on time), `main`
/// the longest the main thread took to run a block posted to it.
nonisolated final class PlaybackDiagnostics: Sendable {

    // MARK: Shared

    /// The log, when the launch arguments ask for it.
    static let shared: PlaybackDiagnostics? = DebugLaunchOptions.diagnostics ? PlaybackDiagnostics() : nil

    /// What the sampler reads from the audio: frames queued and not yet played, and frames the audio thread was asked
    /// for so far.
    struct Probe: Sendable {
        var buffered: @Sendable () -> Int
        var requested: @Sendable () -> Int
    }

    // MARK: State

    private struct State {
        var probe: Probe?
        var lastChunk: Double?
        var lastMessage: Double?
        var longestGap: Double = 0
        var messages = 0
        var ping: Double?
        var longestMain: Double = 0
        var lastPump: Double?
        var longestPump: Double = 0
        var lastSample: Double
        var lastCPU: Double
        var lastRequested: Int?
    }

    private let state: Mutex<State>
    private let start: Double
    private let file: FileHandle?
    private let queue = DispatchQueue(label: "DuplexTurn.diagnostics", qos: .utility)
    private let timers = Mutex<[any DispatchSourceTimer]>([])

    // MARK: Init

    private init() {
        let now = ProcessInfo.processInfo.systemUptime
        start = now
        state = Mutex(State(lastSample: now, lastCPU: Self.cpuSeconds()))

        let folder = URL.documentsDirectory.appending(path: "diagnostics")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
            .dateTimeSeparator(.standard).timeSeparator(.omitted))
        let url = folder.appending(path: "\(name).log")
        FileManager.default.createFile(atPath: url.path(), contents: nil)
        file = try? FileHandle(forWritingTo: url)

        write("start \(Date.now.formatted(.iso8601)), \(ProcessInfo.processInfo.operatingSystemVersionString)")
        startTimers()
    }

    // MARK: Events

    /// A conversation's audio started: the sampler reads these from now on.
    func attach(_ probe: Probe, leadIn: Int, mutesOutput: Bool) {
        state.withLock { $0.probe = probe; $0.lastRequested = nil }
        write("audio started, lead-in \(leadIn / 24) ms\(mutesOutput ? ", muted" : "")")
    }

    func detach() {
        state.withLock { $0.probe = nil }
        write("audio stopped")
    }

    /// A reply chunk arrived and was queued (`buffered` frames were queued ahead of it).
    func chunk(replyID: Int32, count: Int, first: Int, leadIn: Int, buffered: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        let since = state.withLock { s -> Double? in
            defer { s.lastChunk = now }
            return s.lastChunk.map { now - $0 }
        }
        let after = since.map { ", \(Int($0 * 1000)) ms after the last" } ?? ""
        let silence = leadIn > 0 ? ", lead-in \(leadIn / 24) ms" : ""
        write("chunk \(replyID) +\(count) at \(first), buffered \(max(0, buffered) / 24) ms\(after)\(silence)", at: now)
        if leadIn > 0, first > 0 { write("dry \(replyID) at \(first), lead-in \(leadIn / 24) ms", at: now) }
    }

    /// Any socket message arrived.
    func received() {
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock { s in
            if let last = s.lastMessage { s.longestGap = max(s.longestGap, now - last) }
            s.lastMessage = now
            s.messages += 1
        }
    }

    /// A JSON message, by type: the ones that mark the turns.
    func message(_ message: ServerMessage) {
        let kind: String? = switch message {
        case .ready: "ready"
        case .endpoint: "endpoint"
        case .barge: "barge"
        case .turnDone(let barged): barged ? "turn_done (barged)" : "turn_done"
        case .backchannel: "backchannel"
        case .taskDone: "task_done"
        case .error(let code): "error \(code)"
        case .sessionEnd(let reason): "session_end \(reason)"
        default: nil
        }
        if let kind { write("msg \(kind)") }
    }

    /// A ping's round trip.
    func pinged(_ seconds: Double) {
        state.withLock { $0.ping = seconds }
    }

    /// One pipeline cycle ran.
    func pumped() {
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock { s in
            if let last = s.lastPump { s.longestPump = max(s.longestPump, now - last) }
            s.lastPump = now
        }
    }

    // MARK: Sampling

    private func startTimers() {
        // The main thread's lag, every 100 ms.
        let probe = DispatchSource.makeTimerSource(queue: queue)
        probe.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        probe.setEventHandler { [weak self] in
            let posted = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                let lag = ProcessInfo.processInfo.systemUptime - posted
                self?.state.withLock { $0.longestMain = max($0.longestMain, lag) }
            }
        }
        // A summary every second.
        let sampler = DispatchSource.makeTimerSource(queue: queue)
        sampler.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        sampler.setEventHandler { [weak self] in self?.sample() }
        probe.resume()
        sampler.resume()
        timers.withLock { $0 = [probe, sampler] }
    }

    private func sample() {
        let now = ProcessInfo.processInfo.systemUptime, cpu = Self.cpuSeconds()
        let info = ProcessInfo.processInfo
        let line = state.withLock { s -> String in
            let elapsed = max(0.001, now - s.lastSample)
            var parts = [
                s.ping.map { "ping \(Int($0 * 1000)) ms" } ?? "ping -",
                "gap \(Int(s.longestGap * 1000)) ms",
                "\(s.messages) msgs",
            ]
            if let probe = s.probe {
                let requested = probe.requested()
                if let last = s.lastRequested {
                    parts.append(String(format: "render %.2f", Double(requested - last) / (24_000 * elapsed)))
                }
                s.lastRequested = requested
                parts.append("pump \(Int(s.longestPump * 1000)) ms")
            }
            parts.append("main \(Int(s.longestMain * 1000)) ms")
            parts.append("cpu \(Int((cpu - s.lastCPU) / elapsed * 100))%")
            if let probe = s.probe { parts.append("buffered \(max(0, probe.buffered()) / 24) ms") }
            parts.append("thermal \(Self.name(info.thermalState))")
            parts.append("low power \(info.isLowPowerModeEnabled ? "on" : "off")")

            s.lastSample = now; s.lastCPU = cpu
            s.longestGap = 0; s.messages = 0; s.longestMain = 0; s.longestPump = 0
            return "sample " + parts.joined(separator: ", ")
        }
        write(line, at: now)
    }

    // MARK: Helpers

    private func write(_ line: String, at time: Double = ProcessInfo.processInfo.systemUptime) {
        let text = String(format: "%.3f ", time - start) + line + "\n"
        queue.async { [file] in file?.write(Data(text.utf8)) }
    }

    /// The process's CPU time so far, user and system, in seconds.
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private static func name(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
