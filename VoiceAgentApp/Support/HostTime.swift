//
//  HostTime.swift
//  VoiceAgentApp
//
//  The clock the audio hardware time-stamps with.
//

import Darwin

// MARK: - HostTime

/// Conversions for host time (`mach_absolute_time` ticks), the clock Core Audio stamps every I/O cycle with. Mic
/// capture and reply playback are both on it, which is what lets a mic block say what was playing as it was captured.
nonisolated enum HostTime {

    /// Seconds per tick.
    private static let secondsPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(timebase.numer) / Double(timebase.denom) / 1e9
    }()

    /// A host time in seconds.
    static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * secondsPerTick }

    /// Now, in seconds.
    static var now: Double { seconds(mach_absolute_time()) }
}
