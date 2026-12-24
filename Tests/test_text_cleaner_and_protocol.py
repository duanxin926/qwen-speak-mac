"""Unit and integration tests for QwenSpeak daemon:
1. Markdown noise cleaning (code fences, headings, lists, links, bare URLs)
2. Natural semantic sentence segmentation (Chinese + English + long clause splitting)
3. QPCM binary streaming frame roundtrip & NaN/clipping safety
4. Real offline local MLX Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit streaming synthesis,
   measuring genuine post-warmup first-chunk latency and validating PCM waveform output.
"""

from __future__ import annotations

import base64
import json
import os
import threading
import time
import unittest
import urllib.request
from pathlib import Path

import numpy as np

from daemon.protocol import (
    FLAG_NONE,
    FLAG_SENTENCE_END,
    FLAG_STREAM_END,
    QPCM_HEADER_SIZE,
    decode_qpcm_frame,
    encode_qpcm_frame,
)
from daemon.qwen_tts_daemon import (
    QwenSpeakHTTPServer,
    QwenSpeakRequestHandler,
    TTSEngine,
    resolve_local_model_dir,
)
from daemon.text_cleaner import clean_text, split_sentences


class TestTextCleaner(unittest.TestCase):
    def test_markdown_cleaning_preserves_meaningful_bilingual_text(self) -> None:
        raw = """
### 1. 本地 MLX 引擎架构

- 支持 [Qwen3-TTS 文档](https://github.com/mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit) 离线推理
* 裸链接会被略过：https://example.com/very/long/url?token=123456&foo=bar
- **热常驻**模式首包延迟约 `120ms`。

```python
print("hello QwenSpeak")
```
"""
        cleaned = clean_text(raw)
        self.assertNotIn("###", cleaned)
        self.assertNotIn("```", cleaned)
        self.assertNotIn("https://", cleaned)
        self.assertIn("Qwen3-TTS 文档", cleaned)
        self.assertIn("热常驻模式首包延迟约 120ms。", cleaned)
        self.assertIn('print("hello QwenSpeak")', cleaned)

    def test_sentence_splitting_bilingual_and_long_clauses(self) -> None:
        raw = (
            "QwenSpeak.app 使用本地 0.6B 模型实现流式朗读。Hello world! "
            "这是一段故意写得很长的中文测试句子，包含多个逗号分隔的语义子句，用来验证当单句超过九十个字符的时候，"
            "切分器能够在逗号处进行优雅的二次切分，而不会生硬地从词语中间截断导致朗读停顿异常，从而保持自然顺畅的语音节奏。"
        )
        sentences = split_sentences(raw, max_chars=90)
        self.assertGreaterEqual(len(sentences), 3)
        # Ensure decimal/filename dots did not falsely split QwenSpeak.app or 0.6B
        self.assertIn("QwenSpeak.app 使用本地 0.6B 模型实现流式朗读。", sentences[0])
        self.assertEqual(sentences[1], "Hello world!")
        for s in sentences:
            self.assertLessEqual(len(s), 90)


class TestQPCMProtocol(unittest.TestCase):
    def test_encode_decode_roundtrip_and_sanitization(self) -> None:
        samples = np.array([0.0, 0.5, -0.5, 2.5, -3.0, np.nan, np.inf], dtype=np.float32)
        blob = encode_qpcm_frame(samples, sample_rate=24000, sentence_index=3, flags=FLAG_SENTENCE_END | FLAG_STREAM_END)
        self.assertEqual(len(blob), QPCM_HEADER_SIZE + len(samples) * 4)

        frame, next_off = decode_qpcm_frame(blob, 0)
        self.assertEqual(next_off, len(blob))
        self.assertEqual(frame.sample_rate, 24000)
        self.assertEqual(frame.sentence_index, 3)
        self.assertEqual(frame.flags, FLAG_SENTENCE_END | FLAG_STREAM_END)
        self.assertTrue(np.all(np.isfinite(frame.samples)))
        self.assertTrue(np.all(frame.samples >= -1.0))
        self.assertTrue(np.all(frame.samples <= 1.0))
        self.assertAlmostEqual(float(frame.samples[1]), 0.5, places=6)
        self.assertAlmostEqual(float(frame.samples[3]), 1.0, places=6)
        self.assertAlmostEqual(float(frame.samples[4]), -1.0, places=6)


class TestRealMLXDaemonIntegration(unittest.TestCase):
    """End-to-end test against the real local ModelScope Qwen3-TTS-0.6B-8bit checkpoint."""

    def test_local_offline_streaming_latency_and_waveform(self) -> None:
        model_dir = resolve_local_model_dir()
        self.assertIsNotNone(model_dir, "Local ModelScope Qwen3-TTS-0.6B cache must exist")
        assert model_dir is not None
        self.assertTrue((model_dir / "config.json").is_file())
        self.assertTrue((model_dir / "model.safetensors").is_file())

        token = "test-secret-token-123"
        engine = TTSEngine(model_path=str(model_dir), idle_unload_minutes=0, streaming_interval=0.32)
        server = QwenSpeakHTTPServer(("127.0.0.1", 0), QwenSpeakRequestHandler, engine=engine, token=token)
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.1}, daemon=True)
        thread.start()

        try:
            # 1. Unauthorized request must return 401
            with self.assertRaises(urllib.error.HTTPError) as ctx:
                urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=5)
            self.assertEqual(ctx.exception.code, 401)

            # 2. Preload + warmup
            preload_req = urllib.request.Request(
                f"http://127.0.0.1:{port}/preload",
                data=json.dumps({"warmup": True}).encode("utf-8"),
                headers={"Content-Type": "application/json", "X-QwenSpeak-Token": token},
                method="POST",
            )
            with urllib.request.urlopen(preload_req, timeout=60) as resp:
                preload_json = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(preload_json["ok"])
            self.assertTrue(preload_json["loaded"])
            self.assertEqual(preload_json["sample_rate"], 24000)

            # 3. Real bilingual streaming synthesis over HTTP chunked QPCM
            test_text = "### QwenSpeak 实测\n欢迎使用 **QwenSpeak**，本地 MLX 驱动的 Swift 6 原生划词朗读工具。"
            speak_req = urllib.request.Request(
                f"http://127.0.0.1:{port}/speak",
                data=json.dumps({"text": test_text, "voice": "vivian", "request_id": "ut-1"}).encode("utf-8"),
                headers={"Content-Type": "application/json", "X-QwenSpeak-Token": token},
                method="POST",
            )

            t0 = time.perf_counter()
            first_chunk_ms = None
            raw_stream = bytearray()
            with urllib.request.urlopen(speak_req, timeout=60) as resp:
                self.assertEqual(resp.status, 200)
                sent_hdr = resp.headers.get("X-QwenSpeak-Sentences-B64")
                self.assertIsNotNone(sent_hdr)
                decoded_sentences = json.loads(base64.b64decode(sent_hdr).decode("utf-8"))
                self.assertGreaterEqual(len(decoded_sentences), 1)

                while True:
                    chunk = resp.read(4096)
                    if not chunk:
                        break
                    if first_chunk_ms is None:
                        first_chunk_ms = (time.perf_counter() - t0) * 1000.0
                    raw_stream.extend(chunk)

            self.assertIsNotNone(first_chunk_ms)
            assert first_chunk_ms is not None
            # Decode all QPCM frames
            offset = 0
            frames = []
            while offset < len(raw_stream):
                frame, offset = decode_qpcm_frame(bytes(raw_stream), offset)
                frames.append(frame)

            self.assertGreater(len(frames), 2)
            all_pcm = np.concatenate([f.samples for f in frames if f.samples.size > 0])
            self.assertGreater(all_pcm.size, 24000)  # At least 1 second of audio
            rms = float(np.sqrt(np.mean(all_pcm**2)))
            self.assertGreater(rms, 0.01, "Synthesized audio must contain non-silent waveform")
            self.assertTrue(np.all(np.isfinite(all_pcm)))
            print(
                f"\n[REAL MLX BENCH] first_chunk_ms={first_chunk_ms:.1f}ms, "
                f"frames={len(frames)}, samples={all_pcm.size} ({all_pcm.size/24000:.2f}s audio), rms={rms:.4f}"
            )
            self.assertLess(first_chunk_ms, 1000.0, "Post-warmup first chunk should arrive well under 1s")

            # 4. Unload frees model cleanly
            unload_req = urllib.request.Request(
                f"http://127.0.0.1:{port}/unload",
                data=b"{}",
                headers={"Content-Type": "application/json", "X-QwenSpeak-Token": token},
                method="POST",
            )
            with urllib.request.urlopen(unload_req, timeout=15) as resp:
                unload_json = json.loads(resp.read().decode("utf-8"))
            self.assertFalse(unload_json["loaded"])
        finally:
            engine.shutdown()
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
