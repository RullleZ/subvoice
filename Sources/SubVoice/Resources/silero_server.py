#!/usr/bin/env python3
import os
import sys
import gc
import io
import json
import hashlib
import time
import wave
import socket
import threading
from collections import OrderedDict
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler

import asyncio
import numpy as np
import torch
import soundfile as sf

try:
    import edge_tts
    EDGE_TTS_AVAILABLE = True
except ImportError:
    EDGE_TTS_AVAILABLE = False

try:
    import miniaudio
    MINIAUDIO_AVAILABLE = True
except ImportError:
    MINIAUDIO_AVAILABLE = False

try:
    os.environ.setdefault("HF_HUB_DISABLE_XET", "1")
    import mlx.core as mx
    from mlx_audio.tts.utils import load_model as mlx_load_model
    from mlx_audio.utils import load_audio as mlx_load_audio
    MLX_AUDIO_AVAILABLE = True
except ImportError:
    mx = None
    MLX_AUDIO_AVAILABLE = False

# On Apple Silicon (and desktop CPUs), Silero v5 small kernels run 3x faster on 1 thread (~20ms vs ~62ms on 4 threads)
try:
    torch.set_num_threads(1)
    torch.set_num_interop_threads(1)
except Exception:
    pass

try:
    from piper import PiperVoice
    PIPER_AVAILABLE = True
except ImportError:
    PIPER_AVAILABLE = False

SERVER_VERSION = 5

# Find model paths (prefer Application Support so app updates stay tiny)
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
CANDIDATE_MODELS_DIRS = [
    os.environ.get("SUBVOICE_MODELS_DIR", ""),
    os.path.expanduser("~/Library/Application Support/SubVoice/models"),
    "/Library/Application Support/SubVoice/models",
    os.path.join(SCRIPT_DIR, "models"),
]
MODELS_DIR = next((d for d in CANDIDATE_MODELS_DIRS if d and os.path.isdir(d)), os.path.join(SCRIPT_DIR, "models"))
print(f"Using models directory: {MODELS_DIR}")
MODEL_V4_PATH = os.path.join(MODELS_DIR, "v4_ru.pt")
MODEL_V5_PATH = os.path.join(MODELS_DIR, "v5_4_ru.pt")
PIPER_DIR = os.path.join(MODELS_DIR, "piper")
CACHE_DIR = "/tmp/subvoice_audio_cache"
os.makedirs(CACHE_DIR, exist_ok=True)

device = torch.device("cpu")
model_v4 = None
model_v5 = None
model_lock = threading.Lock()

# Fast in-memory LRU cache of WAV bytes (eliminates disk I/O completely)
WAV_RAM_CACHE: "OrderedDict[str, bytes]" = OrderedDict()
WAV_RAM_CACHE_MAX = 256
cache_lock = threading.Lock()

if os.path.exists(MODEL_V5_PATH):
    try:
        model_v5 = torch.package.PackageImporter(MODEL_V5_PATH).load_pickle("tts_models", "model")
        model_v5.to(device)
        # Pre-warm TorchScript/JIT kernels so even the very first subtitle is ~20ms
        with torch.inference_mode():
            _ = model_v5.apply_tts(text="Привет.", speaker="xenia", sample_rate=48000)
        print("Silero v5.4 (48kHz, 1-thread turbo) loaded & warmed up!")
    except Exception as e:
        print(f"Failed to load Silero v5: {e}", file=sys.stderr)

if os.path.exists(MODEL_V4_PATH):
    try:
        model_v4 = torch.package.PackageImporter(MODEL_V4_PATH).load_pickle("tts_models", "model")
        model_v4.to(device)
        print("Silero v4 loaded successfully!")
    except Exception as e:
        print(f"Failed to load Silero v4: {e}", file=sys.stderr)

PIPER_VOICES = {}
QWEN3_REFS_DIR = os.path.join(MODELS_DIR, "qwen3_refs")
QWEN3_REF_TEXT = "Спокойный ровный голос для естественной русской озвучки диалогов в игре."
QWEN3_REF_CACHE = {}

# Registry of Apple Silicon MLX multilingual TTS models (all support Russian via zero-shot cloning / multilingual training)
MLX_MODEL_REPOS = {
    "qwen3": "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-8bit",
    "qwen3_17b": "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-8bit",
    "chatterbox": "mlx-community/chatterbox-multilingual-v3",
    "fish": "mlx-community/fish-audio-drama-3-4bit",
    "voxcpm": "mlx-community/VoxCPM2-8bit",
}
ACTIVE_MLX_KEY = None
ACTIVE_MLX_MODEL = None
mlx_model_lock = threading.Lock()


def resample_to_24k(audio_np: np.ndarray, src_sr: int) -> np.ndarray:
    """Resamples 1D float32 audio to 24kHz for uniform PCM streaming to SileroBridge."""
    if src_sr == 24000 or audio_np.size == 0 or src_sr <= 0:
        return audio_np
    target_len = max(1, int(round(audio_np.size * (24000.0 / float(src_sr)))))
    x_old = np.linspace(0.0, 1.0, num=audio_np.size, endpoint=False)
    x_new = np.linspace(0.0, 1.0, num=target_len, endpoint=False)
    return np.interp(x_new, x_old, audio_np).astype(np.float32)


def get_qwen3_ref_audio(gender: str, style: str):
    """Returns a cached 24kHz mx.array Russian reference voice (auto-synthesizes offline via Silero v5 if missing)."""
    norm_gender = "female" if gender in ("female", "serena", "vivian", "ono_anna", "sohee") else "male"
    norm_style = style if style in ("calm", "deep", "lively") else "calm"
    key = f"{norm_gender}_{norm_style}"
    if key in QWEN3_REF_CACHE:
        return QWEN3_REF_CACHE[key]

    os.makedirs(QWEN3_REFS_DIR, exist_ok=True)
    wav_path = os.path.join(QWEN3_REFS_DIR, f"{key}.wav")
    if not os.path.exists(wav_path):
        # Fallback to calm ref of same gender if specific style wav missing
        calm_path = os.path.join(QWEN3_REFS_DIR, f"{norm_gender}_calm.wav")
        if os.path.exists(calm_path):
            wav_path = calm_path
        else:
            # 100% offline self-healing: generate clean 4s Russian reference using Silero v5
            m = model_v5 or model_v4
            if m is not None:
                spk = "xenia" if norm_gender == "female" else "aidar"
                with torch.inference_mode():
                    arr = m.apply_tts(
                        text=QWEN3_REF_TEXT,
                        speaker=spk,
                        sample_rate=24000,
                    ).numpy()
                arr = trim_silence_and_fade(arr, 24000, trail_pad_ms=40)
                sf.write(wav_path, arr, 24000)

    if os.path.exists(wav_path) and MLX_AUDIO_AVAILABLE:
        ref_arr = mlx_load_audio(wav_path, sample_rate=24000)
        QWEN3_REF_CACHE[key] = ref_arr
        return ref_arr
    return None


def get_mlx_model(engine_key: str):
    """Lazily loads an MLX TTS model by engine_key, keeping only 1 MLX model in unified RAM at a time."""
    global ACTIVE_MLX_KEY, ACTIVE_MLX_MODEL
    if not MLX_AUDIO_AVAILABLE:
        return None
    repo_id = MLX_MODEL_REPOS.get(engine_key)
    if not repo_id:
        return None
    if ACTIVE_MLX_KEY == engine_key and ACTIVE_MLX_MODEL is not None:
        return ACTIVE_MLX_MODEL
    with mlx_model_lock:
        if ACTIVE_MLX_KEY == engine_key and ACTIVE_MLX_MODEL is not None:
            return ACTIVE_MLX_MODEL
        if ACTIVE_MLX_MODEL is not None:
            print(f"Unloading previous MLX model '{ACTIVE_MLX_KEY}' to free unified RAM...")
            ACTIVE_MLX_MODEL = None
            ACTIVE_MLX_KEY = None
            gc.collect()
            if mx is not None:
                mx.clear_cache()
        print(f"Loading MLX TTS model '{engine_key}' ({repo_id})...")
        m = mlx_load_model(repo_id)
        ACTIVE_MLX_KEY = engine_key
        ACTIVE_MLX_MODEL = m
        print(f"MLX TTS model '{engine_key}' loaded & ready!")
    return ACTIVE_MLX_MODEL


def get_piper_voice(name: str):
    if not PIPER_AVAILABLE:
        return None
    if name in PIPER_VOICES:
        return PIPER_VOICES[name]

    onnx_file = os.path.join(PIPER_DIR, f"ru_RU-{name}-medium.onnx")
    json_file = f"{onnx_file}.json"
    if os.path.exists(onnx_file) and os.path.exists(json_file):
        try:
            voice = PiperVoice.load(onnx_file, config_path=json_file)
            PIPER_VOICES[name] = voice
            print(f"Piper voice '{name}' loaded successfully!")
            return voice
        except Exception as e:
            print(f"Failed to load Piper voice {name}: {e}", file=sys.stderr)
    return None


def trim_silence_and_fade(audio: np.ndarray, sample_rate: int, trail_pad_ms: int = 35) -> np.ndarray:
    """Trims dead leading silence (~50ms) and trailing silence (~220ms) for snappy dubbing."""
    if audio.size == 0:
        return audio
    nz = np.flatnonzero(np.abs(audio) > 0.008)
    if nz.size == 0:
        return audio

    lead_pad = int(sample_rate * 0.006)   # 6ms clean onset
    trail_pad = int(sample_rate * max(0, min(300, trail_pad_ms)) / 1000.0)
    start = max(0, int(nz[0]) - lead_pad)
    end = min(audio.size, int(nz[-1]) + 1 + trail_pad)
    trimmed = audio[start:end].copy()

    # Tiny 3ms edge fade to guarantee zero click artifacts
    fade_len = min(int(sample_rate * 0.003), trimmed.size // 4)
    if fade_len > 1:
        ramp = np.linspace(0.0, 1.0, fade_len, dtype=trimmed.dtype)
        trimmed[:fade_len] *= ramp
        trimmed[-fade_len:] *= ramp[::-1]
    return trimmed


def float_audio_to_wav_bytes(audio: np.ndarray, sample_rate: int) -> bytes:
    """Fast PCM Int16 WAV encoding entirely in RAM (zero disk I/O)."""
    pcm16 = np.clip(audio * 32767.0, -32768.0, 32767.0).astype("<i2").tobytes()
    buf = io.BytesIO()
    with wave.open(buf, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(pcm16)
    return buf.getvalue()


def synthesize_to_wav_bytes(text: str, speaker: str, trail_pad_ms: int = 35) -> tuple[bytes, float]:
    cache_key = hashlib.md5(f"v{SERVER_VERSION}_{speaker}_{trail_pad_ms}_{text}".encode("utf-8")).hexdigest()
    with cache_lock:
        cached = WAV_RAM_CACHE.get(cache_key)
        if cached is not None:
            WAV_RAM_CACHE.move_to_end(cache_key)
            return cached, 0.0

    t0 = time.perf_counter()
    if speaker.startswith("piper:"):
        piper_name = speaker.split(":", 1)[1]
        with model_lock:
            voice = get_piper_voice(piper_name)
            if voice is None:
                raise ValueError(f"Piper model '{piper_name}' not available")
            buf = io.BytesIO()
            with wave.open(buf, "wb") as wav_file:
                voice.synthesize_wav(text, wav_file)
            wav_bytes = buf.getvalue()
        # Trim leading/trailing silence from Piper WAV too
        try:
            data_f, sr = sf.read(io.BytesIO(wav_bytes), dtype="float32")
            data_f = trim_silence_and_fade(data_f, sr, trail_pad_ms=trail_pad_ms)
            wav_bytes = float_audio_to_wav_bytes(data_f, sr)
        except Exception:
            pass
    elif speaker.startswith("v5:"):
        sub_speaker = speaker.split(":", 1)[1]
        m = model_v5 or model_v4
        if m is None:
            raise ValueError("Silero model not loaded")
        with model_lock, torch.inference_mode():
            audio = m.apply_tts(text=text, speaker=sub_speaker, sample_rate=48000).numpy()
        audio = trim_silence_and_fade(audio, 48000, trail_pad_ms=trail_pad_ms)
        wav_bytes = float_audio_to_wav_bytes(audio, 48000)
    else:
        m = model_v4 or model_v5
        if m is None:
            raise ValueError("Silero model not loaded")
        with model_lock, torch.inference_mode():
            audio = m.apply_tts(text=text, speaker=speaker, sample_rate=24000).numpy()
        audio = trim_silence_and_fade(audio, 24000, trail_pad_ms=trail_pad_ms)
        wav_bytes = float_audio_to_wav_bytes(audio, 24000)

    dur_ms = (time.perf_counter() - t0) * 1000.0
    with cache_lock:
        WAV_RAM_CACHE[cache_key] = wav_bytes
        WAV_RAM_CACHE.move_to_end(cache_key)
        while len(WAV_RAM_CACHE) > WAV_RAM_CACHE_MAX:
            WAV_RAM_CACHE.popitem(last=False)
    return wav_bytes, dur_ms


class FastThreadingHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def finish_request(self, request, client_address):
        try:
            request.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except Exception:
            pass
        super().finish_request(request, client_address)


class SileroHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        pass  # suppress default access logs to keep stdout clean

    def _send_bytes(self, status: int, content_type: str, payload: bytes, extra_headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Connection", "keep-alive")
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        if self.path == "/health":
            resp = {
                "status": "ready",
                "server_version": SERVER_VERSION,
                "speakers": [
                    "v5:aidar", "v5:xenia", "v5:baya", "v5:kseniya",
                    "kseniya", "baya", "xenia", "aidar", "eugene",
                    "piper:dmitri", "piper:irina", "piper:denis", "piper:ruslan"
                ],
                "sample_rate": 48000
            }
            self._send_bytes(200, "application/json", json.dumps(resp).encode("utf-8"))
        else:
            self._send_bytes(404, "text/plain", b"Not Found")

    def do_POST(self):
        if self.path == "/shutdown":
            self._send_bytes(200, "application/json", b'{"status":"shutting_down"}')
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return

        if self.path not in ("/synthesize", "/synthesize_wav", "/synthesize_stream"):
            self._send_bytes(404, "text/plain", b"Not Found")
            return

        content_length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(content_length)
        try:
            data = json.loads(body.decode("utf-8"))
            text = data.get("text", "").strip()
            speaker = data.get("speaker", "aidar")

            if not text:
                self._send_bytes(400, "application/json", json.dumps({"error": "Empty text"}).encode("utf-8"))
                return

            if self.path == "/synthesize_stream":
                self._handle_stream(text, speaker, data)
                return

            trail_pad_ms = int(data.get("trail_pad_ms", 35))
            wav_bytes, dur_ms = synthesize_to_wav_bytes(text, speaker, trail_pad_ms=trail_pad_ms)

            if self.path == "/synthesize_wav":
                self._send_bytes(
                    200,
                    "audio/wav",
                    wav_bytes,
                    extra_headers={"X-Inference-Ms": f"{dur_ms:.1f}"}
                )
            else:
                # Backward-compatible file path endpoint
                cache_key = hashlib.md5(f"v{SERVER_VERSION}_{speaker}_{text}".encode("utf-8")).hexdigest()
                out_wav = os.path.join(CACHE_DIR, f"{cache_key}.wav")
                if not os.path.exists(out_wav):
                    with open(out_wav, "wb") as f:
                        f.write(wav_bytes)
                resp = {
                    "status": "ok",
                    "file": out_wav,
                    "speaker": speaker,
                    "inference_ms": dur_ms
                }
                self._send_bytes(200, "application/json", json.dumps(resp).encode("utf-8"))
        except Exception as e:
            self._send_bytes(500, "application/json", json.dumps({"error": str(e)}).encode("utf-8"))

    def _handle_stream(self, text: str, speaker: str, params: dict):
        """Streams raw 24kHz 16-bit mono PCM chunks in real time over HTTP/1.1."""
        self.send_response(200)
        self.send_header("Content-Type", "audio/pcm")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        try:
            if speaker.startswith("edge:"):
                if not EDGE_TTS_AVAILABLE or not MINIAUDIO_AVAILABLE:
                    raise RuntimeError("edge-tts or miniaudio not installed")
                voice_key = speaker.split(":", 1)[1].lower()
                voice_map = {
                    "svetlana": "ru-RU-SvetlanaNeural",
                    "dmitry": "ru-RU-DmitryNeural",
                }
                edge_voice = voice_map.get(voice_key, "ru-RU-SvetlanaNeural")
                edge_rate = int(params.get("edge_rate", 0))
                edge_pitch = int(params.get("edge_pitch", 0))
                rate_str = f"{edge_rate:+d}%"
                pitch_str = f"{edge_pitch:+d}Hz"

                async def stream_edge():
                    comm = edge_tts.Communicate(text, edge_voice, rate=rate_str, pitch=pitch_str)
                    mp3_pending = bytearray()
                    async for chunk in comm.stream():
                        if chunk.get("type") == "audio":
                            mp3_pending.extend(chunk["data"])
                    if mp3_pending:
                        dec = miniaudio.decode(
                            bytes(mp3_pending),
                            output_format=miniaudio.SampleFormat.SIGNED16,
                            nchannels=1,
                            sample_rate=24000,
                        )
                        samples = np.frombuffer(dec.samples, dtype=np.int16).astype(np.float32) / 32768.0
                        samples = trim_silence_and_fade(samples, 24000)
                        pcm = np.clip(samples * 32767.0, -32768.0, 32767.0).astype("<i2").tobytes()
                        if pcm:
                            self.wfile.write(pcm)
                            self.wfile.flush()

                asyncio.run(stream_edge())
                return

            if ":" in speaker:
                engine_prefix, voice_arg = speaker.split(":", 1)
                if engine_prefix in MLX_MODEL_REPOS:
                    model = get_mlx_model(engine_prefix)
                    if model is None:
                        raise RuntimeError("mlx-audio not installed")
                    q_voice = voice_arg.lower()
                    q_temp = max(0.55, min(1.00, float(params.get("qwen_temp", 0.72))))
                    q_top_p = max(0.70, min(1.00, float(params.get("qwen_top_p", 0.88))))
                    raw_style = str(params.get("qwen_instruct", "calm")).lower()
                    if "deep" in raw_style or "soft" in raw_style or "subdued" in raw_style:
                        style_key = "deep"
                    elif "lively" in raw_style or "express" in raw_style:
                        style_key = "lively"
                    else:
                        style_key = "calm"

                    ref_audio = get_qwen3_ref_audio(q_voice, style_key)
                    if ref_audio is None:
                        raise RuntimeError(f"Russian reference audio unavailable for {engine_prefix}")

                    max_toks = max(24, min(260, int(len(text) * 2.4) + 24))
                    model_sr = int(getattr(model, "sample_rate", 24000) or 24000)

                    with model_lock:
                        try:
                            if engine_prefix in ("qwen3", "qwen3_17b"):
                                gen = model.generate(
                                    text=text,
                                    ref_audio=ref_audio,
                                    lang_code="russian",
                                    temperature=q_temp,
                                    top_p=q_top_p,
                                    repetition_penalty=1.08,
                                    max_tokens=max_toks,
                                    stream=True,
                                    streaming_interval=0.45,
                                )
                            elif engine_prefix == "chatterbox":
                                gen = model.generate(
                                    text=text,
                                    ref_audio=ref_audio,
                                    lang_code="ru",
                                    temperature=q_temp,
                                    exaggeration=0.35,
                                    cfg_weight=0.5,
                                    max_tokens=max_toks * 2,
                                    stream=True,
                                    streaming_interval=0.6,
                                )
                            elif engine_prefix == "fish":
                                gen = model.generate(
                                    text=text,
                                    ref_audio=ref_audio,
                                    ref_text=QWEN3_REF_TEXT,
                                    temperature=q_temp,
                                    top_p=q_top_p,
                                    max_tokens=max_toks * 2,
                                    stream=True,
                                    streaming_interval=0.45,
                                )
                            elif engine_prefix == "voxcpm":
                                gen = model.generate(
                                    text=text,
                                    ref_audio=ref_audio,
                                    ref_text=QWEN3_REF_TEXT,
                                    inference_timesteps=10,
                                    cfg_value=2.0,
                                    max_tokens=max_toks * 2,
                                )
                            else:
                                raise RuntimeError(f"Unsupported MLX engine: {engine_prefix}")

                            for result in gen:
                                audio_np = np.asarray(result.audio, dtype=np.float32).reshape(-1)
                                chunk_sr = int(getattr(result, "sample_rate", model_sr) or model_sr)
                                if audio_np.size > 0:
                                    if chunk_sr != 24000:
                                        audio_np = resample_to_24k(audio_np, chunk_sr)
                                    pcm16 = np.clip(audio_np * 32767.0, -32768.0, 32767.0).astype("<i2").tobytes()
                                    self.wfile.write(pcm16)
                                    self.wfile.flush()
                        finally:
                            if mx is not None:
                                mx.clear_cache()
                    return
        except Exception as e:
            print(f"Stream synthesis error ({speaker}): {e}", file=sys.stderr)


def run():
    server_address = ("127.0.0.1", 18942)
    httpd = FastThreadingHTTPServer(server_address, SileroHandler)
    print(f"Silero Turbo Server v{SERVER_VERSION} running on http://127.0.0.1:18942 (1-thread + HTTP/1.1 keep-alive)")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    httpd.server_close()


if __name__ == "__main__":
    run()
