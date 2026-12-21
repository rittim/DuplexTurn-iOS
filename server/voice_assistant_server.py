"""Reference Full-Duplex Voice Assistant Server for DuplexTurn-iOS.

Connects DuplexTurn-Nano (24.5 MB INT8 ONNX CPU turn-taking & 2-channel echo-proof barge-in)
with any OpenAI-compatible LLM (OpenAI, Ollama, vLLM, LM Studio, llama.cpp), local Whisper STT,
and Kokoro-82M 24 kHz TTS.

Speaks the DuplexTurn-iOS WebSocket protocol:
  - GET  /health  -> JSON health/config check
  - GET  /voices  -> JSON voice catalog for the iOS voice picker
  - WS   /ws      -> Full-duplex binary audio + JSON events:
      * Client -> Server binary: [int32 reply_id][int32 reply_sample (-1 if silent)][int16 x 320 @ 16 kHz]
      * Server -> Client binary: [int32 reply_id][int16 x N @ 24 kHz]
      * JSON control/state events (ready, state, endpoint, reply, barge, turn_done, voice, threshold)

Quick start:
  export DUPLEXTURN_MODEL=/path/to/DuplexTurn/weights/duplexturn-nano/onnx   # or HF repo id
  export LLM_BASE_URL=http://localhost:11434/v1                       # Ollama, vLLM, or https://api.openai.com/v1
  export LLM_MODEL=llama3.2                                           # or gpt-4o-mini
  export LLM_API_KEY=                                                 # required for OpenAI / hosted APIs
  python server/voice_assistant_server.py
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import re
import struct
import threading
import time
from typing import Any

import httpx
import numpy as np
import torch
import uvicorn
from fastapi import FastAPI, WebSocket, WebSocketDisconnect
from kokoro import KPipeline
from scipy.signal import resample_poly
from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

from duplexturn.nano import load_nano_onnx

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("duplexturn-voice")

MIC_SR = 16_000
REPLY_SR = 24_000
MIC_BLOCK = 320       # 20 ms @ 16 kHz
HOP_BLOCKS = 2        # default 40 ms hop for Nano v2.1 (auto-adjusts to 4 = 80 ms for v2.0/v1.0)
WIN_SAMPLES = 96_000  # 6.0 s rolling window for DuplexTurn-Nano
HIST_EXTRA = 8_000    # 0.5 s extra agent reference history for zero-free lag alignment (> 450 ms max lag)
BARGEIN_WARMUP_MS = 320.0  # start-of-reply warm-up gate suppressing echo-onset bursts

# ---------------------------------------------------------------------------
# Configuration via environment variables (no hardcoded hosts or secrets)
# ---------------------------------------------------------------------------
DUPLEXTURN_MODEL = os.environ.get("DUPLEXTURN_MODEL", "weights/duplexturn-nano/onnx")
DUPLEXTURN_REVISION = os.environ.get("DUPLEXTURN_REVISION") or None
NANO_THREADS = int(os.environ.get("NANO_THREADS", "4"))

LLM_BASE_URL = os.environ.get("LLM_BASE_URL", "http://localhost:11434/v1").rstrip("/")
LLM_API_KEY = os.environ.get("LLM_API_KEY", "")
LLM_MODEL = os.environ.get("LLM_MODEL", "llama3.2")

WHISPER_MODEL = os.environ.get("WHISPER_MODEL", "openai/whisper-large-v3-turbo")
STT_DEVICE = os.environ.get(
    "STT_DEVICE",
    "cuda" if torch.cuda.is_available() else ("mps" if torch.backends.mps.is_available() else "cpu"),
)
TTS_DEVICE = os.environ.get("TTS_DEVICE", "cuda" if torch.cuda.is_available() else "cpu")
PORT = int(os.environ.get("PORT", "8097"))
HOST = os.environ.get("HOST", "0.0.0.0")

VOICES = ["af_heart", "af_bella", "bf_emma", "am_adam", "bm_george"]
DEFAULT_VOICE = "af_heart"
VOICE_LABELS = {
    "af_heart": "Nova (af_heart)",
    "af_bella": "Bella (af_bella)",
    "bf_emma": "Emma (bf_emma)",
    "am_adam": "Adam (am_adam)",
    "bm_george": "George (bm_george)",
}
VOICE_LANG = {
    "af_heart": "a",
    "af_bella": "a",
    "bf_emma": "b",
    "am_adam": "a",
    "bm_george": "b",
}

SLIDERS = [
    {"name": "ep_thr", "type": "float", "label": "End of turn", "lo": 0.15, "hi": 0.95, "step": 0.01, "decimals": 2, "scale": 1, "unit": "", "meter": "p_end"},
    {"name": "barge_thr", "type": "float", "label": "Barge-in", "lo": 0.30, "hi": 0.95, "step": 0.01, "decimals": 2, "scale": 1, "unit": "", "meter": "yield"},
    {"name": "bc_thr", "type": "float", "label": "Backchannel", "lo": 0.10, "hi": 1.00, "step": 0.01, "decimals": 2, "scale": 1, "unit": "", "meter": "bc", "off": 1.0},
    {"name": "pause_ms", "type": "int", "label": "Min pause", "lo": 160, "hi": 800, "step": 40, "decimals": 0, "scale": 1, "unit": " ms"},
]

SYSTEM_PROMPT = os.environ.get(
    "SYSTEM_PROMPT",
    "You are Nova, a warm, natural, sharp voice assistant speaking aloud on a phone call. "
    "Keep replies concise and conversational (usually 1 to 3 short sentences unless asked for detail). "
    "Never use markdown, bullet points, asterisks, emojis, or stage directions; write plain spoken text only.",
)

app = FastAPI(title="DuplexTurn Voice Assistant Server")

NANO = None
NANO_LOCK = threading.Lock()
STT_PROC = None
STT_MOD = None
STT_DTYPE = torch.float32
STT_LOCK = threading.Lock()
TTS_PIPES: dict[str, KPipeline] = {}
TTS_LOCK = threading.Lock()
ACTIVE_LOCK = asyncio.Lock()
ACTIVE_SESSION = False


def _get_tts(voice: str) -> KPipeline:
    lang = VOICE_LANG.get(voice, "a")
    if lang not in TTS_PIPES:
        TTS_PIPES[lang] = KPipeline(lang_code=lang, repo_id="hexgrad/Kokoro-82M", device=TTS_DEVICE)
    return TTS_PIPES[lang]


def _synth_sentence(text: str, voice: str) -> np.ndarray:
    clean = re.sub(r"[*_`#>\[\]]+", "", text).strip()
    if not clean:
        return np.zeros(0, dtype=np.float32)
    with TTS_LOCK:
        pipe = _get_tts(voice)
        parts = [np.asarray(a, dtype=np.float32) for _, _, a in pipe(clean, voice=voice)]
        if TTS_DEVICE == "cuda" and torch.cuda.is_available():
            torch.cuda.synchronize()
    if not parts:
        return np.zeros(0, dtype=np.float32)
    return np.clip(np.concatenate(parts), -1.0, 1.0)


def _transcribe_local(audio_16k: np.ndarray) -> str:
    t0 = time.perf_counter()
    with STT_LOCK:
        inp = STT_PROC(audio_16k, sampling_rate=MIC_SR, return_tensors="pt").input_features.to(
            STT_DEVICE, dtype=STT_DTYPE
        )
        with torch.inference_mode():
            ids = STT_MOD.generate(inp, max_new_tokens=96, do_sample=False, num_beams=1)
        if STT_DEVICE == "cuda" and torch.cuda.is_available():
            torch.cuda.synchronize()
        text = STT_PROC.batch_decode(ids, skip_special_tokens=True)[0].strip()
    log.info("STT (%s, %.0f ms): %r", STT_DEVICE, (time.perf_counter() - t0) * 1000, text)
    return text


def _nano_predict(
    user_ring: np.ndarray,
    agent_ring: np.ndarray | None,
    stream_state: Any = None,
    u_chunk: np.ndarray | None = None,
    a_chunk: np.ndarray | None = None,
    use_duplex: bool = False,
) -> list[dict[str, Any]]:
    with NANO_LOCK:
        if stream_state is not None and getattr(NANO, "is_streaming_v2", False):
            outs = NANO.step_stream_ticks(stream_state, u_chunk, a_chunk, use_duplex=use_duplex)
            return outs if outs else [stream_state.last_out]
        return [NANO.predict(user_ring, agent_ring)]


def _estimate_echo_lag_ms(u: np.ndarray, a: np.ndarray, max_lag_ms: int = 450) -> tuple[float, float]:
    """Estimate acoustic speaker-to-mic delay (ms) via 10 ms RMS envelope cross-correlation.

    Positive lag means mic audio `u` lags agent audio `a` (u[t] ~= a[t - lag]).
    Robust to nonlinear speakerphone EQ/clipping and room reverberation.
    """
    n = 64_000  # last 4.0 s -> 400 frames at 10 ms
    u_env = np.sqrt(np.mean(u[-n:].reshape(-1, 160) ** 2, axis=1) + 1e-10)
    a_env = np.sqrt(np.mean(a[-n:].reshape(-1, 160) ** 2, axis=1) + 1e-10)
    if float(a_env.max()) < 0.012 or float(u_env.max()) < 0.008:
        return 0.0, 0.0
    u0 = u_env - u_env.mean()
    a0 = a_env - a_env.mean()
    denom = float(np.linalg.norm(u0) * np.linalg.norm(a0))
    if denom < 1e-8:
        return 0.0, 0.0
    max_k = max_lag_ms // 10
    best_r, best_k = -1.0, 0
    m = len(a0)
    for k in range(-max_k, max_k + 1):
        if k >= 0:
            r = float(np.dot(u0[k:], a0[: m - k])) / denom
        else:
            r = float(np.dot(u0[: m + k], a0[-k:])) / denom
        if r > best_r:
            best_r, best_k = r, k
    return best_k * 10.0, best_r


def _shift_samples(x: np.ndarray, lag_ms: float) -> np.ndarray:
    """Shift 16 kHz audio by `lag_ms` (positive delays signal forward to align with lagged mic echo)."""
    s = int(round(lag_ms * 16.0))
    if s == 0:
        return x
    out = np.zeros_like(x)
    if s > 0:
        if s < len(x):
            out[s:] = x[:-s]
    else:
        k = -s
        if k < len(x):
            out[:-k] = x[k:]
    return out


def _align_reference(hist: np.ndarray, lag_ms: float, win: int) -> np.ndarray:
    """Slice `win` samples of agent reference delayed by `lag_ms` from `hist` without zero-filling on long replies.

    Clamps negative lag estimates to 0 ms so estimation noise never zero-fills a short streaming hop.
    """
    lag_pos = max(0.0, lag_ms)
    s = int(round(lag_pos * 16.0))
    if 0 <= s <= len(hist) - win:
        return hist[len(hist) - win - s : len(hist) - s]
    return _shift_samples(hist[-win:], lag_pos)


def _split_ready_sentence(buf: str, is_first: bool = False) -> tuple[str | None, str]:
    """Pop the next speakable clause/sentence from streaming LLM text (flushes first clause early)."""
    m = re.search(r"([.!?]+(?:\s+|$)|\n+)", buf)
    if m and m.end() >= (10 if is_first else 14):
        return buf[: m.end()].strip(), buf[m.end() :]
    clause_min = 35 if is_first else 85
    if len(buf) >= clause_min:
        m2 = re.search(r"([,;:\u2014\u2013]\s+|\s+-\s+)", buf[24:])
        if m2:
            cut = 24 + m2.end()
            return buf[:cut].strip(), buf[cut:]
    return None, buf


@app.on_event("startup")
def _startup() -> None:
    global NANO, STT_PROC, STT_MOD, STT_DTYPE
    log.info("Loading DuplexTurn-Nano INT8 ONNX (%s, rev=%s, %d CPU threads)...", DUPLEXTURN_MODEL, DUPLEXTURN_REVISION, NANO_THREADS)
    NANO = load_nano_onnx(DUPLEXTURN_MODEL, quantized=True, num_threads=NANO_THREADS, revision=DUPLEXTURN_REVISION)
    if getattr(NANO, "is_streaming_v2", False):
        st = NANO.create_stream_state()
        z = np.zeros(NANO.tick_samples, dtype=np.float32)
        NANO.step_stream(st, z, None, use_duplex=False)
        st.reset()
        NANO.step_stream(st, z, z, use_duplex=True)
    else:
        z = np.zeros(WIN_SAMPLES, dtype=np.float32)
        NANO.predict(z, None)
        NANO.predict(z, z)

    STT_DTYPE = torch.bfloat16 if STT_DEVICE == "cuda" else (torch.float16 if STT_DEVICE == "mps" else torch.float32)
    log.info("Loading Whisper STT (%s on %s, %s)...", WHISPER_MODEL, STT_DEVICE, STT_DTYPE)
    STT_PROC = AutoProcessor.from_pretrained(WHISPER_MODEL)
    STT_MOD = AutoModelForSpeechSeq2Seq.from_pretrained(
        WHISPER_MODEL, torch_dtype=STT_DTYPE, attn_implementation="sdpa"
    ).to(STT_DEVICE).eval()
    _transcribe_local(np.zeros(MIC_SR, dtype=np.float32))

    log.info("Loading Kokoro-82M TTS on %s...", TTS_DEVICE)
    _synth_sentence("Ready.", DEFAULT_VOICE)
    log.info("Ready! DuplexTurn-Nano + STT=%s (%s) + LLM=%s (%s) + Kokoro (%s)", WHISPER_MODEL, STT_DEVICE, LLM_BASE_URL, LLM_MODEL, TTS_DEVICE)


@app.get("/health")
async def health():
    return {
        "ok": True,
        "turn_model": "DuplexTurn-Nano-INT8",
        "stt": WHISPER_MODEL,
        "stt_device": STT_DEVICE,
        "llm_base_url": LLM_BASE_URL,
        "llm_model": LLM_MODEL,
        "tts": "Kokoro-82M",
    }


@app.get("/voices")
async def voices():
    return {"voices": VOICES, "voice": DEFAULT_VOICE, "labels": VOICE_LABELS}


class VoiceSession:
    def __init__(self, ws: WebSocket) -> None:
        self.ws = ws
        self.send_lock = asyncio.Lock()
        self.voice = DEFAULT_VOICE
        self.thresholds: dict[str, float] = {
            "ep_thr": 0.45,
            "barge_thr": 0.75,
            "bc_thr": 0.50,
            "pause_ms": 200.0,
        }
        self.user_ring = np.zeros(WIN_SAMPLES, dtype=np.float32)
        self.agent_ring = np.zeros(WIN_SAMPLES, dtype=np.float32)
        self.agent_hist = np.zeros(WIN_SAMPLES + HIST_EXTRA, dtype=np.float32)
        self.nano_state = NANO.create_stream_state() if (NANO is not None and getattr(NANO, "is_streaming_v2", False)) else None
        self.hop_blocks = (
            max(1, int(getattr(NANO, "tick_samples", 640)) // MIC_BLOCK)
            if self.nano_state is not None
            else 4
        )
        self.turn_chunks: list[np.ndarray] = []
        self.speech_blocks = 0
        self.silence_blocks = 0
        self.block_count = 0
        self.barge_streak = 0
        self.duplex_elapsed_ms = 0.0
        self.ref_blocks = 0
        self.epoch = 0
        self.has_active_agent_audio = False

        self.speaking = False
        self.reply_seq = 0
        self.active_reply_id = 0
        self.reply_buffers: dict[int, np.ndarray] = {}
        self.reply_buffers_16k: dict[int, np.ndarray] = {}
        self.echo_lag_ms: float | None = None
        self.last_logged_lag_ms: float | None = None
        self.post_play_guard_blocks = 0
        self.caption_milestones: dict[int, list[tuple[int, str]]] = {}
        self.caption_emitted: dict[int, int] = {}
        self.reply_task: asyncio.Task | None = None
        self.turn_busy = False
        self.history: list[dict[str, str]] = [{"role": "system", "content": SYSTEM_PROMPT}]
        self.http = httpx.AsyncClient(timeout=httpx.Timeout(60.0, connect=5.0))
        self._closed = False
        self._last_reply_text = ""

    async def send_json(self, payload: dict[str, Any]) -> None:
        if self._closed:
            return
        async with self.send_lock:
            try:
                await self.ws.send_text(json.dumps(payload))
            except Exception:
                self._closed = True

    async def send_reply_pcm(self, reply_id: int, wav_24k: np.ndarray, cumulative_text: str = "") -> None:
        if self._closed or len(wav_24k) == 0:
            return
        prev = self.reply_buffers.get(reply_id)
        start_sample = 0 if prev is None else len(prev)
        self.reply_buffers[reply_id] = wav_24k if prev is None else np.concatenate([prev, wav_24k])

        wav_16k = resample_poly(wav_24k, 2, 3).astype(np.float32)
        prev16 = self.reply_buffers_16k.get(reply_id)
        self.reply_buffers_16k[reply_id] = wav_16k if prev16 is None else np.concatenate([prev16, wav_16k])

        if len(self.reply_buffers) > 3:
            for old_id in sorted(self.reply_buffers)[:-3]:
                self.reply_buffers.pop(old_id, None)
                self.reply_buffers_16k.pop(old_id, None)
                self.caption_milestones.pop(old_id, None)
                self.caption_emitted.pop(old_id, None)

        if cumulative_text:
            ms = self.caption_milestones.setdefault(reply_id, [])
            ms.append((start_sample, cumulative_text))
            if start_sample == 0:
                self.caption_emitted[reply_id] = 1
                await self.send_json({"type": "reply", "text": cumulative_text})

        pcm16 = np.clip(np.rint(wav_24k * 32767.0), -32768, 32767).astype("<i2")
        step = 2400
        hdr = struct.pack("<i", reply_id)
        for i in range(0, len(pcm16), step):
            if self._closed or reply_id != self.active_reply_id:
                return
            frame = hdr + pcm16[i : i + step].tobytes()
            async with self.send_lock:
                try:
                    await self.ws.send_bytes(frame)
                except Exception:
                    self._closed = True
                    return

    async def _run_reply(self, reply_id: int, audio_16k: np.ndarray) -> None:
        try:
            transcript = await asyncio.to_thread(_transcribe_local, audio_16k)
            if reply_id != self.active_reply_id or self._closed:
                return
            if not transcript or len(re.sub(r"[\W_]+", "", transcript)) == 0:
                await self.send_json({"type": "endpoint", "transcript": ""})
                self.speaking = False
                self.turn_busy = False
                return

            await self.send_json({"type": "endpoint", "transcript": transcript})
            self.speaking = True
            self.epoch += 1
            self.barge_streak = 0
            self.duplex_elapsed_ms = 0.0
            self.ref_blocks = 0
            self.has_active_agent_audio = False
            self.user_ring.fill(0.0)
            self.agent_ring.fill(0.0)
            self.agent_hist.fill(0.0)
            if self.nano_state is not None:
                self.nano_state = NANO.create_stream_state()
            self._last_reply_text = ""
            self.history.append({"role": "user", "content": transcript})
            if len(self.history) > 17:
                self.history = [self.history[0]] + self.history[-16:]

            headers = {"Content-Type": "application/json"}
            if LLM_API_KEY:
                headers["Authorization"] = f"Bearer {LLM_API_KEY}"

            body = {
                "model": LLM_MODEL,
                "messages": self.history,
                "stream": True,
                "max_tokens": 220,
                "temperature": 0.7,
            }

            t_llm = time.perf_counter()
            first_audio_logged = False
            full_spoken = ""
            pending = ""
            in_think = False

            async with self.http.stream("POST", f"{LLM_BASE_URL}/chat/completions", headers=headers, json=body) as resp:
                resp.raise_for_status()
                async for line in resp.aiter_lines():
                    if reply_id != self.active_reply_id or self._closed:
                        return
                    if not line.startswith("data:"):
                        continue
                    raw = line[5:].strip()
                    if raw == "[DONE]":
                        break
                    try:
                        chunk = json.loads(raw)
                        delta = chunk["choices"][0].get("delta", {})
                        tok = delta.get("content") or ""
                    except Exception:
                        continue
                    if not tok:
                        continue

                    pending += tok
                    if "<think>" in pending:
                        in_think = True
                    if in_think:
                        if "</think>" in pending:
                            pending = pending.split("</think>", 1)[1]
                            in_think = False
                        else:
                            continue

                    sent, pending = _split_ready_sentence(pending, is_first=not first_audio_logged)
                    while sent:
                        wav = await asyncio.to_thread(_synth_sentence, sent, self.voice)
                        if reply_id != self.active_reply_id or self._closed:
                            return
                        full_spoken = (full_spoken + " " + sent).strip()
                        self._last_reply_text = full_spoken
                        if not first_audio_logged:
                            log.info("First TTS audio in %.0f ms: %r", (time.perf_counter() - t_llm) * 1000, sent)
                            first_audio_logged = True
                        await self.send_reply_pcm(reply_id, wav, cumulative_text=full_spoken)
                        sent, pending = _split_ready_sentence(pending, is_first=False)

            tail = pending.strip()
            if tail and not in_think and reply_id == self.active_reply_id and not self._closed:
                wav = await asyncio.to_thread(_synth_sentence, tail, self.voice)
                if reply_id == self.active_reply_id and not self._closed:
                    full_spoken = (full_spoken + " " + tail).strip()
                    self._last_reply_text = full_spoken
                    if not first_audio_logged:
                        log.info("First TTS audio in %.0f ms: %r", (time.perf_counter() - t_llm) * 1000, tail)
                        first_audio_logged = True
                    await self.send_reply_pcm(reply_id, wav, cumulative_text=full_spoken)

            if full_spoken and reply_id == self.active_reply_id:
                self.history.append({"role": "assistant", "content": full_spoken})
            elif reply_id == self.active_reply_id:
                self.speaking = False
                await self.send_json({"type": "turn_done", "barged": False})
        except asyncio.CancelledError:
            if self._last_reply_text:
                self.history.append({"role": "assistant", "content": self._last_reply_text + " [interrupted]"})
            raise
        except Exception as exc:
            log.exception("Reply pipeline error: %s", exc)
            if reply_id == self.active_reply_id:
                self.speaking = False
                await self.send_json({"type": "turn_done", "barged": False})
        finally:
            if reply_id == self.active_reply_id:
                self.turn_busy = False

    async def trigger_barge_in(self) -> None:
        log.info("BARGE-IN fired on reply %d", self.active_reply_id)
        self.active_reply_id += 1
        if self.reply_task and not self.reply_task.done():
            self.reply_task.cancel()
        self.speaking = False
        self.turn_busy = False
        self.epoch += 1
        self.barge_streak = 0
        self.duplex_elapsed_ms = 0.0
        self.ref_blocks = 0
        self.has_active_agent_audio = False
        self.agent_ring.fill(0.0)
        self.agent_hist.fill(0.0)
        if self.nano_state is not None:
            self.nano_state = NANO.create_stream_state()
        keep = self.user_ring[-9600:].copy()
        self.turn_chunks = [keep]
        self.speech_blocks = 12
        self.silence_blocks = 0
        await self.send_json({"type": "barge"})
        await self.send_json({"type": "turn_done", "barged": True})

    async def handle_mic_frame(self, data: bytes) -> None:
        if len(data) < 8 + 2 * MIC_BLOCK:
            return
        reply_id, reply_sample = struct.unpack_from("<ii", data, 0)
        pcm16 = np.frombuffer(data, dtype="<i2", offset=8, count=MIC_BLOCK)
        u = pcm16.astype(np.float32) / 32768.0

        self.user_ring[:-MIC_BLOCK] = self.user_ring[MIC_BLOCK:]
        self.user_ring[-MIC_BLOCK:] = u

        a = np.zeros(MIC_BLOCK, dtype=np.float32)
        if reply_sample >= 0 and reply_id in self.reply_buffers_16k:
            rbuf16 = self.reply_buffers_16k[reply_id]
            s16 = (reply_sample * 2) // 3
            if s16 < len(rbuf16):
                seg16 = rbuf16[s16 : s16 + MIC_BLOCK]
                if len(seg16) < MIC_BLOCK:
                    seg16 = np.pad(seg16, (0, MIC_BLOCK - len(seg16)))
                a = seg16
                if not self.has_active_agent_audio:
                    self.epoch += 1
                    self.user_ring.fill(0.0)
                    self.agent_ring.fill(0.0)
                    self.agent_hist.fill(0.0)
                    self.user_ring[-MIC_BLOCK:] = u
                    self.duplex_elapsed_ms = 0.0
                    self.ref_blocks = 0
                    self.barge_streak = 0
                    if self.nano_state is not None:
                        self.nano_state = NANO.create_stream_state()
                self.has_active_agent_audio = True
                self.ref_blocks += 1
                # Reveal each sentence's caption in sync with actual iPhone playback (150 ms lead-in)
                ms = self.caption_milestones.get(reply_id)
                if ms:
                    idx = self.caption_emitted.get(reply_id, 0)
                    while idx < len(ms) and reply_sample + 3600 >= ms[idx][0]:
                        await self.send_json({"type": "reply", "text": ms[idx][1]})
                        idx += 1
                    self.caption_emitted[reply_id] = idx
        self.agent_ring[:-MIC_BLOCK] = self.agent_ring[MIC_BLOCK:]
        self.agent_ring[-MIC_BLOCK:] = a
        self.agent_hist[:-MIC_BLOCK] = self.agent_hist[MIC_BLOCK:]
        self.agent_hist[-MIC_BLOCK:] = a

        rms = float(np.sqrt(np.mean(u * u)))
        if self.post_play_guard_blocks > 0:
            self.post_play_guard_blocks -= 1
            if not self.speaking:
                self.turn_chunks.append(u)
                if len(self.turn_chunks) > 10:
                    self.turn_chunks.pop(0)
        elif not self.speaking and not self.turn_busy:
            if rms >= 0.012:
                self.speech_blocks += 1
                self.silence_blocks = 0
                self.turn_chunks.append(u)
            elif self.speech_blocks > 0:
                self.silence_blocks += 1
                self.turn_chunks.append(u)
            else:
                self.turn_chunks.append(u)
                if len(self.turn_chunks) > 10:
                    self.turn_chunks.pop(0)

        self.block_count += 1
        if self.block_count % self.hop_blocks != 0:
            return

        use_duplex = self.speaking and self.has_active_agent_audio
        u_snap = self.user_ring.copy()
        a_snap = None
        lag_just_jumped = False
        est_r = 0.0
        hop_samples = MIC_BLOCK * self.hop_blocks
        a_hop = None
        if use_duplex:
            hist_snap = self.agent_hist.copy()
            a_raw = hist_snap[-WIN_SAMPLES:]
            if self.ref_blocks >= 50:
                est_ms, est_r = _estimate_echo_lag_ms(u_snap, a_raw, max_lag_ms=450)
                if est_r >= 0.50:
                    est_ms = max(0.0, est_ms)
                    if self.echo_lag_ms is None:
                        self.echo_lag_ms = est_ms
                        lag_just_jumped = True
                    elif est_r >= 0.72 and abs(est_ms - self.echo_lag_ms) >= 60.0:
                        self.echo_lag_ms = est_ms
                        lag_just_jumped = True
                    else:
                        self.echo_lag_ms = 0.85 * self.echo_lag_ms + 0.15 * est_ms
                    if self.last_logged_lag_ms is None or abs(self.echo_lag_ms - self.last_logged_lag_ms) >= 30.0:
                        log.info("Echo lag aligned: %+.0f ms (r=%.2f)", self.echo_lag_ms, est_r)
                        self.last_logged_lag_ms = self.echo_lag_ms
            lag_use = max(0.0, self.echo_lag_ms if self.echo_lag_ms is not None else 0.0)
            a_snap = _align_reference(hist_snap, lag_use, WIN_SAMPLES)
            a_hop = _align_reference(hist_snap, lag_use, hop_samples).copy()

        u_hop = u_snap[-hop_samples:].copy()
        tick_epoch = self.epoch
        state_ref = self.nano_state
        outs = await asyncio.to_thread(_nano_predict, u_snap, a_snap, state_ref, u_hop, a_hop, use_duplex)
        if self._closed or tick_epoch != self.epoch:
            return
        out = outs[-1]
        p_end = float(out["eou"][0])
        p_bc = float(out["bargein"][1]) if use_duplex else 0.0
        p_int = float(out["bargein"][2]) if use_duplex else 0.0

        await self.send_json({
            "type": "state",
            "state": "SPEAK" if self.speaking else "LISTEN",
            "p_end": round(p_end, 4),
            "yield": round(p_int, 4),
            "bc": round(p_bc, 4),
        })

        if self.speaking:
            tick_ms = float(getattr(NANO, "tick_ms", 40.0)) if self.nano_state is not None else (hop_samples * 1000.0 / MIC_SR)
            for o_tick in outs:
                if use_duplex:
                    self.duplex_elapsed_ms += tick_ms
                if (
                    use_duplex
                    and self.duplex_elapsed_ms + 1e-6 >= BARGEIN_WARMUP_MS
                    and not lag_just_jumped
                    and rms >= 0.012
                    and float(o_tick["bargein"][2]) >= self.thresholds["barge_thr"]
                    and float(o_tick["bargein"][2]) > float(o_tick["bargein"][1])
                ):
                    self.barge_streak += 1
                    if self.barge_streak >= 3:
                        log.info(
                            "BARGE-IN confirmed (3 ticks: p_int=%.2f, p_bc=%.2f)",
                            float(o_tick["bargein"][2]),
                            float(o_tick["bargein"][1]),
                        )
                        await self.trigger_barge_in()
                        return
                else:
                    self.barge_streak = 0
            return

        if self.turn_busy:
            return
        min_pause_blocks = max(4, int(round(self.thresholds["pause_ms"] / 20.0)))
        if self.speech_blocks >= 6 and self.silence_blocks >= min_pause_blocks:
            if p_end >= self.thresholds["ep_thr"] or self.silence_blocks >= 80:
                turn_audio = np.concatenate(self.turn_chunks)
                self.turn_chunks = []
                self.speech_blocks = 0
                self.silence_blocks = 0
                self.turn_busy = True
                self.reply_seq += 1
                self.active_reply_id = self.reply_seq
                self.reply_task = asyncio.create_task(self._run_reply(self.active_reply_id, turn_audio))

    async def handle_text(self, text: str) -> None:
        if text.startswith("voice:"):
            v = text.split(":", 1)[1].strip()
            if v in VOICES:
                self.voice = v
                await self.send_json({"type": "voice", "voice": v})
        elif text.startswith("set:"):
            parts = text.split(":", 2)
            if len(parts) == 3:
                attr, val_s = parts[1].strip(), parts[2].strip()
                try:
                    val = float(val_s)
                    self.thresholds[attr] = val
                    await self.send_json({"type": "threshold", "attr": attr, "value": val})
                except ValueError:
                    pass
        elif text.startswith("played:"):
            parts = text.split(":")
            if len(parts) >= 2:
                try:
                    rid = int(parts[1])
                    if rid == self.active_reply_id and self.speaking and not self.turn_busy:
                        ms = self.caption_milestones.get(rid)
                        if ms and self.caption_emitted.get(rid, 0) < len(ms):
                            await self.send_json({"type": "reply", "text": ms[-1][1]})
                            self.caption_emitted[rid] = len(ms)
                        self.speaking = False
                        self.has_active_agent_audio = False
                        self.epoch += 1
                        self.duplex_elapsed_ms = 0.0
                        self.ref_blocks = 0
                        self.user_ring.fill(0.0)
                        self.agent_ring.fill(0.0)
                        self.agent_hist.fill(0.0)
                        if self.nano_state is not None:
                            self.nano_state = NANO.create_stream_state()
                        self.post_play_guard_blocks = 12  # 240 ms speakerphone echo-tail guard
                        await self.send_json({"type": "turn_done", "barged": False})
                except ValueError:
                    pass
        elif text.startswith("wake:"):
            on = text.endswith(":on")
            await self.send_json({"type": "wake", "on": on, "awake": not on, "name": "Nova"})

    async def close(self) -> None:
        self._closed = True
        if self.reply_task and not self.reply_task.done():
            self.reply_task.cancel()
        await self.http.aclose()


@app.websocket("/ws")
async def ws_endpoint(ws: WebSocket) -> None:
    global ACTIVE_SESSION
    await ws.accept()
    async with ACTIVE_LOCK:
        if ACTIVE_SESSION:
            await ws.send_text(json.dumps({"type": "busy"}))
            await ws.close()
            return
        ACTIVE_SESSION = True

    sess = VoiceSession(ws)
    try:
        await sess.send_json({
            "type": "ready",
            "mouth": True,
            "voices": VOICES,
            "voice": DEFAULT_VOICE,
            "labels": VOICE_LABELS,
            "max_session_s": 0,
            "wake": {"on": False, "awake": True, "name": "Nova"},
            "thresholds": sess.thresholds,
            "sliders": SLIDERS,
        })
        while True:
            msg = await ws.receive()
            if msg.get("type") == "websocket.disconnect":
                break
            if "bytes" in msg and msg["bytes"]:
                await sess.handle_mic_frame(msg["bytes"])
            elif "text" in msg and msg["text"]:
                await sess.handle_text(msg["text"])
    except WebSocketDisconnect:
        pass
    finally:
        await sess.close()
        async with ACTIVE_LOCK:
            ACTIVE_SESSION = False


if __name__ == "__main__":
    uvicorn.run(app, host=HOST, port=PORT)
