//
//  TuningState.swift
//  VoiceAgentApp
//
//  Live tuning of the turn-taking thresholds, ported from the web page's `web/lib/tuning.ts`.
//

import Foundation

// MARK: - ThresholdSlider

/// One tunable threshold, as the the server plugin declares it in `ready`.
///
/// Ranges are in display units: display = value × `scale`. A slider with an `off` value reads as "off" from that
/// value on (the panel shows a switch for it).
nonisolated struct ThresholdSlider: Sendable, Equatable, Identifiable, Decodable {

    enum Kind: String, Sendable, Decodable {
        case int, float
    }

    let name: String
    let kind: Kind
    let label: String
    let lo: Double
    let hi: Double
    let step: Double
    let decimals: Int
    let scale: Double
    let unit: String
    /// The meter it marks, if any.
    let meter: TuningMeter?
    /// Any value from this one on reads as off.
    let off: Double?

    var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, label, lo, hi, step, decimals, scale, unit, meter, off
        case kind = "type"
    }

    init(name: String, kind: Kind = .float, label: String, lo: Double, hi: Double, step: Double, decimals: Int = 2,
         scale: Double = 1, unit: String = "", meter: TuningMeter? = nil, off: Double? = nil) {
        self.name = name; self.kind = kind; self.label = label; self.lo = lo; self.hi = hi; self.step = step
        self.decimals = decimals; self.scale = scale; self.unit = unit; self.meter = meter; self.off = off
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .float
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? name
        lo = try c.decodeIfPresent(Double.self, forKey: .lo) ?? 0
        hi = try c.decodeIfPresent(Double.self, forKey: .hi) ?? 1
        step = try c.decodeIfPresent(Double.self, forKey: .step) ?? 0.01
        decimals = try c.decodeIfPresent(Int.self, forKey: .decimals) ?? 2
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        meter = try? c.decodeIfPresent(TuningMeter.self, forKey: .meter)
        off = try c.decodeIfPresent(Double.self, forKey: .off)
    }

    // MARK: Values

    /// Whether `value` reads as off.
    func isOff(_ value: Double) -> Bool { off.map { value >= $0 } ?? false }

    /// The value as the panel shows it: `"0.92"`, `"600 ms"`, or `"off"`.
    func formatted(_ value: Double) -> String {
        isOff(value) ? "off" : (value * scale).formatted(.number.precision(.fractionLength(decimals))) + unit
    }

    /// Value → the slider's position (display units).
    func position(of value: Double) -> Double { value * scale }

    /// The slider's position → value (rounded for an int threshold).
    func value(at position: Double) -> Double {
        let value = position / scale
        return kind == .int ? value.rounded() : value
    }

    /// The value as the `set:` command sends it: an int threshold without a decimal point.
    func wireValue(_ value: Double) -> String {
        kind == .int ? String(Int(value.rounded())) : String(value)
    }
}

// MARK: - TuningMeter

/// The turn-taking heads' meters.
nonisolated enum TuningMeter: String, Sendable, CaseIterable, Decodable {
    case endOfTurn = "p_end"
    case yield
    case backchannel = "bc"

    /// The classic page's names for them.
    var title: String {
        switch self {
        case .endOfTurn: "p_end"
        case .yield: "yield"
        case .backchannel: "backchan"
        }
    }
}

// MARK: - TuningState

/// The tuning panel's state: the sliders, this conversation's values, and the meters.
///
/// The values belong to the conversation, so they reset when it ends. A moved slider shows at once; the server echoes each
/// value back (`threshold`), and while a drag's echoes are still coming back only the last one counts.
nonisolated struct TuningState: Sendable, Equatable {

    var sliders: [ThresholdSlider] = []
    var values: [String: Double] = [:]
    var meters: [TuningMeter: Double] = [:]
    /// The last value the user set for each threshold, until the server echoes it back.
    var sent: [String: Double] = [:]

    // MARK: Reducer

    /// Applies a conversation event. A port of `tune` in `tuning.ts`.
    mutating func reduce(_ action: ConversationState.Action) {
        switch action {
        case .connecting, .closed:
            self = TuningState()
        case .message(.ready(let info), _):
            sliders = info.sliders
            values = info.thresholds
        case .message(.threshold(let name, let value), _):
            if let pending = sent[name], pending != value { return }   // an older echo of a drag
            sent[name] = nil
            values[name] = value
        case .message(.state(let meters), _):
            self.meters = [.endOfTurn: meters.endOfTurn, .yield: meters.yield, .backchannel: meters.backchannel]
        default:
            break
        }
    }

    /// The user moved a slider: shown at once (the caller sends it to the server).
    mutating func set(_ name: String, to value: Double) {
        values[name] = value
        sent[name] = value
    }

    // MARK: Queries

    /// A threshold's current value, or the bottom of its range before one is known.
    func value(of slider: ThresholdSlider) -> Double {
        values[slider.name] ?? slider.value(at: slider.lo)
    }

    /// Where a meter's threshold sits (0…1), or `nil` if no slider marks it, or it's off.
    func mark(for meter: TuningMeter) -> Double? {
        guard let slider = sliders.first(where: { $0.meter == meter }),
              let value = values[slider.name], !slider.isOff(value) else { return nil }
        return value
    }

    func level(of meter: TuningMeter) -> Double { meters[meter] ?? 0 }
}
