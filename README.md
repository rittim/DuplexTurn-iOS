# DuplexTurn-iOS

**Website & Live Browser Demo:** [duplexturn.ai](https://duplexturn.ai) | **Weights (Hugging Face):** [neilonix88/DuplexTurn](https://huggingface.co/neilonix88/DuplexTurn) | **Model & Python SDK:** [rittim/DuplexTurn](https://github.com/rittim/DuplexTurn)

A native SwiftUI full-duplex voice assistant client for iOS (**iOS 18+**, zero third-party SPM dependencies) built as the companion mobile app for **DuplexTurn**, paired with a drop-in Python reference server (`server/voice_assistant_server.py`) powered by `DuplexTurn-Nano v2` (audited `v2.1` weights, 24.4 MB duplex / 21.0 MB EoU INT8 ONNX CPU, 40 ms native tick: `1.30 / 1.57 ms` isolated or `1.43 / 1.73 ms` dual-graph on 4 CPU threads) + any OpenAI-compatible LLM.

> **Release status:** All four `DuplexTurn v2` (`2.3.0`) tiers (`Ultra`, `Large v2`, `Small v2`, and audited `Nano v2 =v2.1`) are live on Hugging Face (`neilonix88/DuplexTurn`, pinned weights commit `revision="6a27d9c27e9a06edd3d9828b8773257bd5d91732"`). Set `DUPLEXTURN_MODEL=neilonix88/DuplexTurn` and `DUPLEXTURN_REVISION=6a27d9c27e9a06edd3d9828b8773257bd5d91732` (or point `DUPLEXTURN_MODEL` at a local ONNX directory).

## Highlights

- **Sample-accurate speaker playback tagging:** One `AVAudioEngine` drives both 16 kHz capture and 24 kHz playback on a single host clock (`ReplyPlayer` + `PlaybackLedger` + lock-free `SPSCRing`). Every 20 ms mic frame sent to the server is tagged with `[reply_id, reply_sample]` (the exact reply sample playing on the speaker when that mic block was captured), enabling **2-channel echo-proof barge-in even with iOS hardware Echo Cancellation turned OFF**.
- **60 fps Metal Voice Glow UI:** Full-bleed bottom-edge chromatic voice glow powered by MIT-licensed `VoiceGlowKit` (`libraries.dev/voice`), driven directly by live mic/reply RMS with a side-to-side thinking sweep, barge-in swell, and 3 palettes (*Prism Glow*, *Ocean Glow*, *Sunset Glow*).
- **iOS 18+ compatible:** Uses native interactive Liquid Glass (`.glassEffect`) on iOS 26+ and falls back cleanly to dark frosted glass on iOS 18–25.
- **Zero-dependency iOS app:** Pure Swift 6 + Metal + `AVFAudio`. Open `VoiceAgentApp.xcodeproj`, pick your signing team, and press Run.
- **Works with any backend:** Includes a clean FastAPI reference server (`server/voice_assistant_server.py`) that connects `DuplexTurn-Nano` + Whisper + Kokoro-82M to **Ollama, OpenAI, vLLM, LM Studio, or any OpenAI-compatible API**, or implement the tiny WebSocket wire protocol below in your own stack.

---

## Quick Start (2 Minutes)

### 1. Start the reference voice server

Install `duplexturn` (from the main DuplexTurn repo) and the server requirements:

```bash
pip install "duplexturn[hub]"
pip install -r server/requirements.txt
```

Run against **Ollama** (local), **OpenAI**, or any OpenAI-compatible endpoint:

```bash
# Example A: Local Ollama (auto-downloads Nano v2.1 from Hugging Face)
export DUPLEXTURN_MODEL=neilonix88/DuplexTurn
export DUPLEXTURN_REVISION=6a27d9c27e9a06edd3d9828b8773257bd5d91732
export LLM_BASE_URL=http://localhost:11434/v1
export LLM_MODEL=llama3.2
python server/voice_assistant_server.py

# Example B: OpenAI
export DUPLEXTURN_MODEL=neilonix88/DuplexTurn
export DUPLEXTURN_REVISION=6a27d9c27e9a06edd3d9828b8773257bd5d91732
export LLM_BASE_URL=https://api.openai.com/v1
export LLM_API_KEY=sk-...
export LLM_MODEL=gpt-4o-mini
python server/voice_assistant_server.py
```

The server listens on `http://0.0.0.0:8097` (`GET /health`, `GET /voices`, `WS /ws`).

### 2. Run the iOS app

1. Open `VoiceAgentApp.xcodeproj` in Xcode (iOS 18+ deployment target).
2. Select your Apple Developer signing team under **Signing & Capabilities**.
3. Run on a physical iPhone (or Simulator).
4. Tap **Settings** (top-right) › **Server** and enter your server address (e.g. `http://192.168.1.42:8097`, `http://localhost:8097` on Simulator, or an `https://` URL).
5. Tap the waveform button and talk. Try pausing mid-thought, saying *"mm-hm"* while it speaks, or turning **Echo cancellation OFF** in Settings to test DuplexTurn's 2-channel speakerphone barge-in directly!

---

## Wire Protocol (Integrate Any Backend)

The iOS client is completely backend-agnostic. Any server (Python, Pipecat, LiveKit, Go, Rust, Node.js) that exposes these three routes works out of the box:

### HTTP Routes
- `GET /voices` → `{"voices": ["af_heart", ...], "voice": "af_heart", "labels": {"af_heart": "Nova"}}`
- `GET /health` → `{"ok": true}` (optional, linked from Settings › About)

### WebSocket `WS /ws`

All multi-byte integers are **little-endian**.

#### Binary Frames
| Direction | Layout | Format |
|---|---|---|
| **App → Server** (every 20 ms) | `[int32 reply_id][int32 reply_sample][int16 × 320]` | 16 kHz mono PCM16. `reply_sample` is the 24 kHz sample index of `reply_id` playing on the speaker when captured (`-1` when silent). |
| **Server → App** | `[int32 reply_id][int16 × N]` | 24 kHz mono PCM16 (`reply_id >= 1` for replies; `0` for backchannels). |

#### Text / JSON Frames
- **Client → Server (plain text):**
  - `voice:<id>`: switch voice
  - `set:<name>:<value>`: update a live tuning slider
  - `played:<reply_id>:<samples>`: sent once the speaker has finished playing the last sample of `reply_id`
  - `wake:on` / `wake:off`: toggle wake-word standby
- **Server → Client (JSON):**
  - `{"type": "ready", "mouth": true, "voices": [...], "voice": "...", "labels": {...}, "thresholds": {...}, "sliders": [...]}`
  - `{"type": "state", "state": "LISTEN"|"SPEAK", "p_end": 0.12, "yield": 0.03, "bc": 0.01}` (40 ms meter updates on v2.1; 80 ms on v2.0)
  - `{"type": "endpoint", "transcript": "user speech"}` (user turn finalized)
  - `{"type": "reply", "text": "cumulative assistant reply text"}` (playback-synced captions)
  - `{"type": "barge"}` (flush speaker playback immediately)
  - `{"type": "turn_done", "barged": false}` (end of agent turn)

---

## Key Server Notes for 2-Channel Echo-Proof Barge-In

`server/voice_assistant_server.py` implements three patterns that proved essential on real iPhone speakerphone audio with hardware AEC turned off:
1. **Clear the rolling `user_ring` and `agent_hist` when the agent starts speaking** (and again on the first played sample), replacing `nano_state` atomically and bumping `epoch` so an in-flight worker tick can never overwrite fresh state.
2. **Zero-free lag alignment (`agent_hist = 6.5 s`) with negative-lag clamping:** `voice_assistant_server.py` uses `[reply_id, reply_sample]` plus a fast 10 ms RMS envelope cross-correlation delay aligner (`0..450 ms`, clamping negative estimates to `0 ms` so streaming hops are never zero-filled) sliced from an extra 0.5 s reference buffer without resetting KV state on lag jumps.
3. **320 ms start-of-reply warm-up gate + 3-tick (`120 ms` at 40 ms) barge-in confirmation + `p_int > p_bc`:** suppresses echo-onset bursts and ignores short backchannels (*"mm-hm"*, *"yeah"*) while cutting off cleanly on real interruptions.

---

## License & Attributions

Released under **Apache-2.0** (`LICENSE`). See `THIRD_PARTY_NOTICES.md` for third-party license notices, including **VoiceGlowKit** (MIT, Copyright (c) 2026 Jakub Antalik) and **OrbKit** (MIT, zzzzshawn).
