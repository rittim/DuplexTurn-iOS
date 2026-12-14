//
//  ProtocolTests.swift
//  VoiceAgentAppTests
//
//  The wire protocol: addresses, binary frames and JSON messages, byte for byte as the server expects them.
//

import Foundation
import Testing
@testable import VoiceAgentApp

// MARK: - ServerEndpoint

@Suite("Server addresses")
struct ServerEndpointTests {

    @Test("Every way of typing the default server means the same one", arguments: [
        "http://localhost:8097",
        "http://localhost:8097/",
        "ws://localhost:8097/ws",
        "  http://localhost:8097/ws/  ",
    ])
    func normalisesTheHomeServer(_ typed: String) throws {
        let endpoint = try #require(ServerEndpoint(string: typed))
        #expect(endpoint.webSocketURL.absoluteString == "ws://localhost:8097/ws")
        #expect(endpoint.voicesURL.absoluteString == "http://localhost:8097/voices")
        #expect(endpoint == .home)
    }

    @Test("Plain http keeps a plain WebSocket, and its port")
    func plainHTTP() throws {
        let endpoint = try #require(ServerEndpoint(string: "http://127.0.0.1:7860"))
        #expect(endpoint.webSocketURL.absoluteString == "ws://127.0.0.1:7860/ws")
        #expect(endpoint.voicesURL.absoluteString == "http://127.0.0.1:7860/voices")
        #expect(!endpoint.isSecure)
    }

    @Test("A bare name means https")
    func bareName() throws {
        let endpoint = try #require(ServerEndpoint(string: "voice.example.com"))
        #expect(endpoint.webSocketURL.absoluteString == "wss://voice.example.com/ws")
        #expect(endpoint.isSecure)
    }

    @Test("A path prefix is kept")
    func pathPrefix() throws {
        let endpoint = try #require(ServerEndpoint(string: "https://example.com/duplexturn/"))
        #expect(endpoint.webSocketURL.absoluteString == "wss://example.com/duplexturn/ws")
        #expect(endpoint.voicesURL.absoluteString == "https://example.com/duplexturn/voices")
    }

    @Test("Non-addresses are refused", arguments: ["", "   ", "ftp://example.com", "https://"])
    func refusesNonsense(_ typed: String) {
        #expect(ServerEndpoint(string: typed) == nil)
    }
}

// MARK: - Wire

@Suite("Binary frames")
struct WireFormatTests {

    @Test("A mic block is [int32 id][int32 sample][int16 × n], little-endian")
    func micFrameLayout() {
        let samples: [Float] = [0, 1, -1, 0.5, 2, -2]
        let frame = samples.withUnsafeBufferPointer {
            Wire.micFrame(tag: PlaybackTag(replyID: 7, replySample: 4_800), samples: $0)
        }
        #expect(frame.count == 8 + 2 * samples.count)
        let bytes = [UInt8](frame)
        #expect(bytes[0..<4] == [7, 0, 0, 0])
        #expect(bytes[4..<8] == [0xC0, 0x12, 0, 0])                  // 4800
        let pcm = (0..<samples.count).map { Int16(bitPattern: UInt16(bytes[8 + 2 * $0]) | UInt16(bytes[9 + 2 * $0]) << 8) }
        #expect(pcm == [0, 32767, -32767, 16384, 32767, -32768])    // round(x · 32767), clamped
    }

    @Test("Nothing playing is tagged -1, with the last reply's id")
    func silenceTag() {
        let frame = [Float](repeating: 0, count: 320).withUnsafeBufferPointer {
            Wire.micFrame(tag: .silence(after: 3), samples: $0)
        }
        let bytes = [UInt8](frame)
        #expect(bytes[0..<4] == [3, 0, 0, 0])
        #expect(bytes[4..<8] == [0xFF, 0xFF, 0xFF, 0xFF])
    }

    @Test("A reply chunk decodes to its id and samples at 24 kHz")
    func replyChunk() throws {
        var data = Data([2, 0, 0, 0])
        for value: Int16 in [0, 16384, -32768] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let chunk = try #require(Wire.replyChunk(from: data))
        #expect(chunk.replyID == 2)
        #expect(chunk.samples == [0, 0.5, -1])
        #expect(!chunk.isBackchannel)
    }

    @Test("Truncated frames are refused")
    func truncatedChunk() {
        #expect(Wire.replyChunk(from: Data([1, 0])) == nil)
        #expect(Wire.replyChunk(from: Data([1, 0, 0, 0, 9])) == nil)    // half a sample
    }
}

// MARK: - Server messages

@Suite("JSON messages")
struct ServerMessageTests {

    @Test("ready carries voices, wake mode, thresholds and sliders")
    func ready() throws {
        let json = """
            {"type": "ready", "hop_ms": 80, "sr": 16000, "mouth": true, "voices": ["aria", "mira"], "voice": "mira",
             "labels": {"aria": "Aria (aria)", "mira": "Mira (mira)"}, "max_session_s": 0.0,
             "wake": {"on": false, "awake": false, "name": "Mira", "stay_awake_s": 20},
             "thresholds": {"ep_thr": 0.915, "min_gap": 3},
             "sliders": [{"name": "ep_thr", "type": "float", "label": "End of turn", "lo": 0.5, "hi": 0.99,
                          "step": 0.005, "decimals": 3, "scale": 1, "unit": "", "meter": "p_end", "off": null}]}
            """
        guard case .ready(let info)? = ServerMessage.decode(json) else { Issue.record("not ready"); return }
        #expect(info.mouth)
        #expect(info.voices == ["aria", "mira"])
        #expect(info.voice == "mira")
        #expect(info.wake == WakeState(on: false, awake: false, name: "Mira"))
        #expect(info.thresholds["min_gap"] == 3)
        let slider = try #require(info.sliders.first)
        #expect(slider.meter == .endOfTurn)
        #expect(slider.off == nil)
        #expect(slider.formatted(0.915) == "0.915")
    }

    @Test("Each message type decodes", arguments: [
        (#"{"type": "partial", "text": "what is"}"#, ServerMessage.partial(text: "what is")),
        (#"{"type": "endpoint", "turn_s": 2.9, "by": "head", "transcript": "Hi"}"#, .endpoint(transcript: "Hi")),
        (#"{"type": "reply", "text": "Paris."}"#, .reply(text: "Paris.")),
        (#"{"type": "barge", "yield": 0.8}"#, .barge),
        (#"{"type": "turn_done", "barged": true}"#, .turnDone(barged: true)),
        (#"{"type": "backchannel_done", "text": "Mm-hm.", "aborted": true}"#,
         .backchannelDone(text: "Mm-hm.", aborted: true)),
        (#"{"type": "task_done", "task": 2}"#, .taskDone(task: 2)),
        (#"{"type": "threshold", "attr": "ep_thr", "value": 0.9}"#, .threshold(name: "ep_thr", value: 0.9)),
        (#"{"type": "session_end", "reason": "time_limit"}"#, .sessionEnd(reason: "time_limit")),
        (#"{"type": "busy"}"#, .busy),
        (#"{"type": "bc_cue", "bc": 0.4}"#, .other(type: "bc_cue")),
    ])
    func decodes(_ json: String, _ expected: ServerMessage) {
        #expect(ServerMessage.decode(json) == expected)
    }

    @Test("state carries the meters; SPEAK gives the agent the floor")
    func state() {
        let message = ServerMessage.decode(#"{"type":"state","state":"SPEAK","yield":0.2,"bc":0.1,"hazard":0,"p_end":0.93}"#)
        guard case .state(let meters)? = message else { Issue.record("not state"); return }
        #expect(meters.agentHasFloor)
        #expect(meters.endOfTurn == 0.93)
    }

    @Test("Links without a label use their address; only web links open")
    func links() {
        guard case .links(let links)? = ServerMessage.decode(
            #"{"type":"links","links":[{"url":"https://bbc.co.uk"},{"label":"x","url":"javascript:alert(1)"}]}"#)
        else { Issue.record("not links"); return }
        #expect(links[0].label == "https://bbc.co.uk")
        #expect(links[0].webURL != nil)
        #expect(links[1].webURL == nil)
    }

    @Test("Malformed frames are ignored")
    func malformed() {
        #expect(ServerMessage.decode("not json") == nil)
        #expect(ServerMessage.decode(#"{"no_type": 1}"#) == nil)
    }
}

// MARK: - Voices

@Suite("Voices")
struct VoiceCatalogTests {

    @Test("Characters are named from their labels")
    func names() {
        #expect(AgentCharacter.name(fromLabel: "Mira (mira)", voice: "mira") == "Mira")
        #expect(AgentCharacter.name(fromLabel: nil, voice: "kai") == "kai")
    }

    @Test("The saved voice wins if it's offered, else the server's default")
    func resolve() {
        let catalog = VoiceCatalog(voices: ["aria", "mira"], defaultVoice: "mira", labels: [:])
        #expect(catalog.resolve(saved: "aria") == "aria")
        #expect(catalog.resolve(saved: "gone") == "mira")
        #expect(catalog.resolve(saved: nil) == "mira")
        #expect(VoiceCatalog(voices: ["kai"], defaultVoice: nil, labels: [:]).resolve(saved: nil) == "kai")
    }
}
