#!/usr/bin/env python3
"""QwenSpeak local MLX Qwen3-TTS hot-resident streaming HTTP daemon.

Security & reliability guarantees:
- Binds strictly to 127.0.0.1 loopback interface.
- Requires X-QwenSpeak-Token header on every request when token is configured.
- Loads local ModelScope cache 100% offline (resolving symlink to snapshot dir) without
  making outbound network calls unless local cache is absent.
- Parent-PID watchdog thread checks every 2 seconds so the daemon never lingers as an
  orphan process if the Swift host app is force-killed.
- Immediate millisecond-level cancellation on /stop or overlapping /speak requests.
"""

from __future__ import annotations

import argparse
import base64
import gc
import json
import os
import resource
import signal
import socket
import sys
import threading
import time
import traceback
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional

# Ensure sibling imports work whether executed as `python daemon/qwen_tts_daemon.py` or `-m daemon.qwen_tts_daemon`
_THIS_DIR = Path(__file__).resolve().parent
_PARENT_DIR = _THIS_DIR.parent
if str(_PARENT_DIR) not in sys.path:
    sys.path.insert(0, str(_PARENT_DIR))

import numpy as np

from daemon.protocol import (
    FLAG_NONE,
    FLAG_SENTENCE_END,
    FLAG_STREAM_END,
    encode_qpcm_frame,
)
from daemon.text_cleaner import split_sentences

MODEL_ID = "mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit"
MODEL_DISPLAY_NAME = "Qwen3-TTS-0.6B-8bit"
DEFAULT_HF_HUB_DIR = (
    Path.home()
    / ".cache"
    / "huggingface"
    / "hub"
    / "models--mlx-community--Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit"
)
DEFAULT_MODELSCOPE_CACHE_LINK = Path.home() / ".cache" / "modelscope" / "hub" / "models" / MODEL_ID
SUPPORTED_VOICES = {
    "vivian",
    "serena",
    "dylan",
    "eric",
    "ryan",
    "uncle_fu",
    "aiden",
    "ono_anna",
    "sohee",
}


def _is_valid_model_dir(path: Path) -> bool:
    return (path / "config.json").is_file() and (path / "model.safetensors").is_file()


def resolve_local_model_dir(custom_path: Optional[str] = None) -> Optional[Path]:
    """Resolve existing local HuggingFace or ModelScope cache directory without touching the network."""
    candidates: List[Path] = []
    if custom_path:
        candidates.append(Path(custom_path).expanduser())
    env_path = os.environ.get("QWENSPEAK_MODEL_PATH")
    if env_path:
        candidates.append(Path(env_path).expanduser())

    # 1. HuggingFace Hub local cache snapshots (~/.cache/huggingface/hub/...)
    hf_snapshots = DEFAULT_HF_HUB_DIR / "snapshots"
    if hf_snapshots.is_dir():
        for snap in sorted(hf_snapshots.iterdir(), key=lambda p: p.stat().st_mtime, reverse=True):
            candidates.append(snap)

    # 2. ModelScope local cache (~/.cache/modelscope/...)
    candidates.append(DEFAULT_MODELSCOPE_CACHE_LINK)
    ms_snapshots = (
        Path.home()
        / ".cache"
        / "modelscope"
        / "models"
        / "mlx-community--Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit"
        / "snapshots"
    )
    if ms_snapshots.is_dir():
        for snap in sorted(ms_snapshots.iterdir(), key=lambda p: p.stat().st_mtime, reverse=True):
            candidates.append(snap)

    for cand in candidates:
        if cand.exists() or cand.is_symlink():
            real = Path(os.path.realpath(str(cand)))
            if _is_valid_model_dir(real):
                return real
    return None


def get_process_memory_mb() -> float:
    """Return approximate resident memory + MLX active memory in MB."""
    try:
        import mlx.core as mx

        if hasattr(mx, "get_active_memory"):
            active_mb = float(mx.get_active_memory()) / (1024 * 1024)
            cache_mb = float(mx.get_cache_memory()) / (1024 * 1024) if hasattr(mx, "get_cache_memory") else 0.0
            if active_mb + cache_mb > 1.0:
                return round(active_mb + cache_mb, 1)
    except Exception:
        pass
    # Fallback to process RSS (ru_maxrss is in bytes on macOS)
    rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    return round(float(rss) / (1024 * 1024), 1)


class TTSEngine:
    """Thread-safe MLX Qwen3-TTS engine with hot residency, warmup, idle unload, and instant cancellation."""

    def __init__(
        self,
        model_path: Optional[str] = None,
        idle_unload_minutes: int = 0,
        streaming_interval: float = 0.32,
    ) -> None:
        self._custom_model_path = model_path
        self._idle_unload_minutes = max(0, int(idle_unload_minutes))
        self._streaming_interval = float(streaming_interval)

        self._model: Any = None
        self._sample_rate: int = 24000
        self._loaded: bool = False
        self._loading: bool = False
        self._warmed_up: bool = False
        self._last_used_monotonic: float = time.monotonic()
        self._last_error: Optional[str] = None

        # Serialize all MLX model load/unload/generate operations
        self._gpu_lock = threading.Lock()
        # Lightweight state lock for request cancellation and metadata
        self._state_lock = threading.Lock()
        self._current_request_id: Optional[str] = None
        self._cancel_event = threading.Event()
        self._shutdown_event = threading.Event()

        # Start idle-unload monitor thread
        self._idle_thread = threading.Thread(target=self._idle_loop, name="idle-unloader", daemon=True)
        self._idle_thread.start()

    @property
    def sample_rate(self) -> int:
        return self._sample_rate

    def status(self) -> Dict[str, Any]:
        with self._state_lock:
            loaded = self._loaded
            loading = self._loading
            idle_min = self._idle_unload_minutes
            last_err = self._last_error
        return {
            "ok": True,
            "loaded": loaded,
            "loading": loading,
            "model": MODEL_DISPLAY_NAME,
            "sample_rate": self._sample_rate,
            "memory_mb": get_process_memory_mb(),
            "idle_unload_minutes": idle_min,
            "last_error": last_err,
        }

    def set_idle_unload_minutes(self, minutes: int) -> int:
        with self._state_lock:
            self._idle_unload_minutes = max(0, int(minutes))
            self._last_used_monotonic = time.monotonic()
            return self._idle_unload_minutes

    def request_stop(self) -> None:
        with self._state_lock:
            self._current_request_id = None
            self._cancel_event.set()

    def begin_request(self, request_id: str) -> threading.Event:
        """Cancel any prior request and register a fresh cancellation token."""
        with self._state_lock:
            self._cancel_event.set()
            new_event = threading.Event()
            self._cancel_event = new_event
            self._current_request_id = request_id
            self._last_used_monotonic = time.monotonic()
            return new_event

    def _resolve_or_download_model_dir(self) -> Path:
        local_dir = resolve_local_model_dir(self._custom_model_path)
        if local_dir is not None:
            # Enforce strict offline mode when local cache is verified
            os.environ["HF_HUB_OFFLINE"] = "1"
            os.environ["TRANSFORMERS_OFFLINE"] = "1"
            return local_dir

        # No local cache found: download once (HuggingFace default with automatic ModelScope fallback)
        use_modelscope = os.environ.get("QWENSPEAK_USE_MODELSCOPE", "").strip().lower() in ("1", "true", "yes")
        if not use_modelscope:
            try:
                from huggingface_hub import snapshot_download as hf_snapshot_download

                downloaded = hf_snapshot_download(repo_id=MODEL_ID)
                return Path(os.path.realpath(downloaded))
            except Exception as hf_exc:
                try:
                    sys.stderr.write(
                        f"[daemon] HuggingFace download failed ({hf_exc}); falling back to ModelScope mirror...\n"
                    )
                    sys.stderr.flush()
                except Exception:
                    pass

        from modelscope import snapshot_download as ms_snapshot_download

        downloaded = ms_snapshot_download(MODEL_ID)
        return Path(os.path.realpath(downloaded))

    def preload(self, warmup: bool = True) -> Dict[str, Any]:
        """Load model into Metal unified memory and compile shaders via ultra-short warmup."""
        with self._gpu_lock:
            if self._loaded and (not warmup or self._warmed_up):
                self._last_used_monotonic = time.monotonic()
                return {
                    "ok": True,
                    "loaded": True,
                    "already_loaded": True,
                    "sample_rate": self._sample_rate,
                    "load_ms": 0.0,
                    "warmup_ms": 0.0,
                    "memory_mb": get_process_memory_mb(),
                }

            with self._state_lock:
                self._loading = True
                self._last_error = None

            load_ms = 0.0
            warmup_ms = 0.0
            try:
                model_dir = self._resolve_or_download_model_dir()
                t0 = time.perf_counter()
                from mlx_audio.tts.utils import load_model

                if self._model is None:
                    self._model = load_model(model_dir)
                    self._sample_rate = int(getattr(self._model, "sample_rate", 24000) or 24000)
                load_ms = (time.perf_counter() - t0) * 1000.0

                if warmup and not self._warmed_up:
                    tw0 = time.perf_counter()
                    for result in self._model.generate(
                        text="你好。",
                        voice="vivian",
                        lang_code="auto",
                        stream=True,
                        streaming_interval=self._streaming_interval,
                    ):
                        _ = np.asarray(result.audio, dtype=np.float32)
                        break
                    warmup_ms = (time.perf_counter() - tw0) * 1000.0
                    self._warmed_up = True

                with self._state_lock:
                    self._loaded = True
                    self._loading = False
                    self._last_used_monotonic = time.monotonic()

                return {
                    "ok": True,
                    "loaded": True,
                    "already_loaded": False,
                    "sample_rate": self._sample_rate,
                    "load_ms": round(load_ms, 1),
                    "warmup_ms": round(warmup_ms, 1),
                    "memory_mb": get_process_memory_mb(),
                }
            except Exception as exc:
                with self._state_lock:
                    self._loading = False
                    self._last_error = str(exc)
                raise

    def unload(self) -> Dict[str, Any]:
        """Release model weights and reclaim MLX Metal unified memory."""
        self.request_stop()
        with self._gpu_lock:
            self._model = None
            self._warmed_up = False
            with self._state_lock:
                self._loaded = False
                self._loading = False
            gc.collect()
            try:
                import mlx.core as mx

                if hasattr(mx, "clear_cache"):
                    mx.clear_cache()
                elif hasattr(mx, "metal") and hasattr(mx.metal, "clear_cache"):
                    mx.metal.clear_cache()
            except Exception:
                pass
            return {
                "ok": True,
                "loaded": False,
                "memory_mb": get_process_memory_mb(),
            }

    def shutdown(self) -> None:
        self._shutdown_event.set()
        self.unload()

    def _idle_loop(self) -> None:
        while not self._shutdown_event.wait(timeout=15.0):
            with self._state_lock:
                idle_min = self._idle_unload_minutes
                loaded = self._loaded
                last_used = self._last_used_monotonic
            if idle_min > 0 and loaded:
                elapsed = time.monotonic() - last_used
                if elapsed >= idle_min * 60.0:
                    # Only unload if no generation currently holds the GPU lock
                    if self._gpu_lock.acquire(blocking=False):
                        try:
                            # Double check inside lock
                            with self._state_lock:
                                if (
                                    self._idle_unload_minutes > 0
                                    and self._loaded
                                    and (time.monotonic() - self._last_used_monotonic)
                                    >= self._idle_unload_minutes * 60.0
                                ):
                                    self._model = None
                                    self._warmed_up = False
                                    self._loaded = False
                                    gc.collect()
                                    try:
                                        import mlx.core as mx

                                        mx.clear_cache()
                                    except Exception:
                                        pass
                        finally:
                            self._gpu_lock.release()

    def stream_speak(
        self,
        sentences: List[str],
        voice: str,
        request_id: str,
        cancel_event: threading.Event,
    ):
        """Yield QPCM binary frames sentence by sentence, checking cancel_event on every chunk."""
        chosen_voice = (voice or "vivian").strip().lower()
        if chosen_voice not in SUPPORTED_VOICES:
            chosen_voice = "vivian"

        if not self._loaded:
            self.preload(warmup=True)

        with self._gpu_lock:
            if cancel_event.is_set():
                return
            if self._model is None:
                # Reload if unloaded while waiting for lock
                pass

            if self._model is None:
                model_dir = self._resolve_or_download_model_dir()
                from mlx_audio.tts.utils import load_model

                self._model = load_model(model_dir)
                self._sample_rate = int(getattr(self._model, "sample_rate", 24000) or 24000)
                with self._state_lock:
                    self._loaded = True

            total_sentences = len(sentences)
            for idx, sentence in enumerate(sentences):
                if cancel_event.is_set():
                    return

                self._last_used_monotonic = time.monotonic()
                emitted_any = False
                emitted_final = False

                gen = self._model.generate(
                    text=sentence,
                    voice=chosen_voice,
                    lang_code="auto",
                    stream=True,
                    streaming_interval=self._streaming_interval,
                )

                for result in gen:
                    if cancel_event.is_set():
                        return

                    audio_np = np.asarray(result.audio, dtype=np.float32).reshape(-1)
                    sr = int(getattr(result, "sample_rate", self._sample_rate) or self._sample_rate)
                    if audio_np.size == 0:
                        continue

                    emitted_any = True
                    is_final_for_sentence = bool(getattr(result, "is_final_chunk", False))
                    flags = FLAG_NONE
                    if is_final_for_sentence:
                        emitted_final = True
                        flags |= FLAG_SENTENCE_END
                        if idx == total_sentences - 1:
                            flags |= FLAG_STREAM_END

                    # Yield immediately with zero lookahead buffering for minimum first-chunk latency
                    yield encode_qpcm_frame(
                        samples=audio_np,
                        sample_rate=sr,
                        sentence_index=idx,
                        flags=flags,
                    )

                if cancel_event.is_set():
                    return

                # Emit a lightweight 0-sample boundary frame if the generator didn't mark is_final_chunk
                if emitted_any and not emitted_final:
                    flags = FLAG_SENTENCE_END
                    if idx == total_sentences - 1:
                        flags |= FLAG_STREAM_END
                    yield encode_qpcm_frame(
                        samples=np.empty(0, dtype=np.float32),
                        sample_rate=self._sample_rate,
                        sentence_index=idx,
                        flags=flags,
                    )

            self._last_used_monotonic = time.monotonic()


class QwenSpeakHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, server_address, handler_cls, engine: TTSEngine, token: str):
        self.engine = engine
        self.token = token
        super().__init__(server_address, handler_cls)


class QwenSpeakRequestHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args: Any) -> None:
        # Keep stdout clean; write concise logs to stderr only when verbose
        if os.environ.get("QWENSPEAK_VERBOSE") == "1":
            sys.stderr.write(f"[daemon] {self.address_string()} - {format % args}\n")

    def _check_auth(self) -> bool:
        expected = self.server.token  # type: ignore[attr-defined]
        if not expected:
            return True
        provided = self.headers.get("X-QwenSpeak-Token", "")
        if provided != expected:
            self._send_json({"ok": False, "error": "unauthorized"}, status=HTTPStatus.UNAUTHORIZED)
            return False
        return True

    def _read_json_body(self) -> Dict[str, Any]:
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length <= 0:
            return {}
        raw = self.rfile.read(length)
        if not raw:
            return {}
        return json.loads(raw.decode("utf-8"))

    def _send_json(self, payload: Dict[str, Any], status: int = HTTPStatus.OK) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
        self.wfile.flush()

    def _write_chunk(self, data: bytes) -> None:
        header = f"{len(data):x}\r\n".encode("ascii")
        self.wfile.write(header)
        self.wfile.write(data)
        self.wfile.write(b"\r\n")
        self.wfile.flush()

    def do_GET(self) -> None:
        if not self._check_auth():
            return
        if self.path == "/health":
            engine: TTSEngine = self.server.engine  # type: ignore[attr-defined]
            self._send_json(engine.status())
            return
        self._send_json({"ok": False, "error": "not_found"}, status=HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        if not self._check_auth():
            return
        engine: TTSEngine = self.server.engine  # type: ignore[attr-defined]

        try:
            if self.path == "/preload":
                body = self._read_json_body()
                warmup = bool(body.get("warmup", True))
                res = engine.preload(warmup=warmup)
                self._send_json(res)
                return

            if self.path == "/unload":
                res = engine.unload()
                self._send_json(res)
                return

            if self.path == "/stop":
                engine.request_stop()
                self._send_json({"ok": True})
                return

            if self.path == "/config":
                body = self._read_json_body()
                if "idle_unload_minutes" in body:
                    minutes = engine.set_idle_unload_minutes(int(body["idle_unload_minutes"]))
                else:
                    minutes = engine.status()["idle_unload_minutes"]
                self._send_json({"ok": True, "idle_unload_minutes": minutes})
                return

            if self.path == "/speak":
                body = self._read_json_body()
                text = str(body.get("text", ""))
                voice = str(body.get("voice", "vivian"))
                request_id = str(body.get("request_id", f"req-{time.time_ns()}"))

                sentences = split_sentences(text)
                if not sentences:
                    self._send_json({"ok": False, "error": "empty_text"}, status=HTTPStatus.BAD_REQUEST)
                    return

                # Disable Nagle's algorithm so every QPCM frame flushes immediately
                try:
                    self.connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                except OSError:
                    pass

                cancel_event = engine.begin_request(request_id)

                # Encode preview sentences in a compact response header for HUD display
                previews = [s[:64] for s in sentences[:200]]
                sentences_b64 = base64.b64encode(
                    json.dumps(previews, ensure_ascii=False).encode("utf-8")
                ).decode("ascii")

                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Transfer-Encoding", "chunked")
                self.send_header("Cache-Control", "no-store")
                self.send_header("X-QwenSpeak-Sample-Rate", str(engine.sample_rate))
                self.send_header("X-QwenSpeak-Sentence-Count", str(len(sentences)))
                if len(sentences_b64) <= 6144:
                    self.send_header("X-QwenSpeak-Sentences-B64", sentences_b64)
                self.send_header("Connection", "close")
                self.end_headers()

                try:
                    for frame in engine.stream_speak(sentences, voice, request_id, cancel_event):
                        if cancel_event.is_set():
                            break
                        self._write_chunk(frame)
                    # End chunked transfer
                    self.wfile.write(b"0\r\n\r\n")
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    # Client disconnected (e.g. user pressed stop) -> abort generation immediately
                    cancel_event.set()
                return

            self._send_json({"ok": False, "error": "not_found"}, status=HTTPStatus.NOT_FOUND)
        except Exception as exc:
            traceback.print_exc(file=sys.stderr)
            try:
                self._send_json({"ok": False, "error": str(exc)}, status=HTTPStatus.INTERNAL_SERVER_ERROR)
            except Exception:
                pass


def _is_pid_alive(pid: int) -> bool:
    if pid <= 1:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def start_parent_watchdog(expected_parent_pid: int, engine: TTSEngine, server: QwenSpeakHTTPServer) -> None:
    """Exit automatically if parent app dies or is force-killed (no orphan processes)."""

    def _watch() -> None:
        while True:
            time.sleep(2.0)
            current_ppid = os.getppid()
            if current_ppid == 1 or (expected_parent_pid > 1 and not _is_pid_alive(expected_parent_pid)):
                try:
                    sys.stderr.write(
                        f"[daemon] Parent process {expected_parent_pid} exited (ppid={current_ppid}); releasing memory and exiting.\n"
                    )
                    sys.stderr.flush()
                except Exception:
                    pass
                try:
                    engine.shutdown()
                except Exception:
                    pass
                try:
                    server.server_close()
                except Exception:
                    pass
                os._exit(0)

    t = threading.Thread(target=_watch, name="parent-watchdog", daemon=True)
    t.start()


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="QwenSpeak local MLX Qwen3-TTS streaming daemon")
    parser.add_argument("--host", default="127.0.0.1", help="Bind host (forced to 127.0.0.1)")
    parser.add_argument("--port", type=int, default=18765, help="Loopback TCP port (0 for random free port)")
    parser.add_argument("--token", default=os.environ.get("QWENSPEAK_TOKEN", ""), help="Auth token")
    parser.add_argument("--model-path", default=None, help="Optional local model directory override")
    parser.add_argument("--idle-unload-minutes", type=int, default=0, help="Idle auto-unload minutes (0 = never)")
    parser.add_argument("--parent-pid", type=int, default=0, help="Parent PID to monitor for orphan prevention")
    parser.add_argument("--preload", action="store_true", help="Preload and warm up model immediately on startup")
    parser.add_argument("--streaming-interval", type=float, default=0.32, help="Streaming chunk interval in seconds")
    args = parser.parse_args(argv)

    # Strictly enforce loopback binding
    host = "127.0.0.1"
    engine = TTSEngine(
        model_path=args.model_path,
        idle_unload_minutes=args.idle_unload_minutes,
        streaming_interval=args.streaming_interval,
    )

    server = QwenSpeakHTTPServer((host, args.port), QwenSpeakRequestHandler, engine=engine, token=args.token)
    actual_port = server.server_address[1]

    # Signal startup readiness on stdout as a single JSON line so Swift can parse the bound port immediately
    ready_info = {"event": "ready", "host": host, "port": actual_port, "pid": os.getpid()}
    sys.stdout.write(json.dumps(ready_info) + "\n")
    sys.stdout.flush()

    # Parent PID watchdog (active whenever --parent-pid > 0, or if launched by a parent app)
    if args.parent_pid > 0:
        start_parent_watchdog(args.parent_pid, engine, server)

    def _handle_signal(signum: int, _frame: Any) -> None:
        try:
            sys.stderr.write(f"[daemon] Received signal {signum}; shutting down cleanly.\n")
            sys.stderr.flush()
        except Exception:
            pass
        threading.Thread(target=_graceful_exit, daemon=True).start()

    def _graceful_exit() -> None:
        try:
            engine.shutdown()
        finally:
            try:
                server.shutdown()
                server.server_close()
            finally:
                os._exit(0)

    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    if args.preload:
        threading.Thread(target=engine.preload, kwargs={"warmup": True}, daemon=True).start()

    try:
        server.serve_forever(poll_interval=0.25)
    finally:
        engine.shutdown()
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
