"""QPCM binary streaming frame encoder/decoder.

Frame layout (little-endian, 16-byte header + float32 PCM payload):
  - 4 bytes: magic b"QPCM"
  - 4 bytes: uint32 sample_rate (e.g. 24000)
  - 4 bytes: uint32 num_samples
  - 2 bytes: uint16 sentence_index
  - 2 bytes: uint16 flags (bit 0 = sentence end, bit 1 = stream end)
  - num_samples * 4 bytes: IEEE 754 little-endian float32 mono PCM samples in [-1.0, 1.0]
"""

from __future__ import annotations

import struct
from dataclasses import dataclass
from typing import Tuple

import numpy as np

QPCM_MAGIC = b"QPCM"
QPCM_HEADER_STRUCT = struct.Struct("<4sIIHH")
QPCM_HEADER_SIZE = QPCM_HEADER_STRUCT.size  # 16 bytes

FLAG_NONE = 0x0000
FLAG_SENTENCE_END = 0x0001
FLAG_STREAM_END = 0x0002


@dataclass(frozen=True)
class QPCMFrame:
    sample_rate: int
    samples: np.ndarray  # 1D float32
    sentence_index: int
    flags: int


def encode_qpcm_frame(
    samples: np.ndarray,
    sample_rate: int,
    sentence_index: int = 0,
    flags: int = FLAG_NONE,
) -> bytes:
    """Encode a 1D float32 numpy array into a single QPCM binary frame."""
    pcm = np.asarray(samples, dtype="<f4").reshape(-1)
    if pcm.size > 0:
        # Sanitize NaN/Inf and clip to [-1.0, 1.0]
        if not np.all(np.isfinite(pcm)):
            pcm = np.nan_to_num(pcm, nan=0.0, posinf=1.0, neginf=-1.0)
        pcm = np.clip(pcm, -1.0, 1.0).astype("<f4", copy=False)
    header = QPCM_HEADER_STRUCT.pack(
        QPCM_MAGIC,
        int(sample_rate),
        int(pcm.size),
        int(sentence_index) & 0xFFFF,
        int(flags) & 0xFFFF,
    )
    return header + pcm.tobytes()


def decode_qpcm_frame(data: bytes, offset: int = 0) -> Tuple[QPCMFrame, int]:
    """Decode one QPCM frame starting at offset, returning (frame, next_offset)."""
    if len(data) - offset < QPCM_HEADER_SIZE:
        raise ValueError("Incomplete QPCM header")

    magic, sample_rate, num_samples, sentence_index, flags = QPCM_HEADER_STRUCT.unpack_from(
        data, offset
    )
    if magic != QPCM_MAGIC:
        raise ValueError(f"Invalid QPCM magic: {magic!r}")

    payload_start = offset + QPCM_HEADER_SIZE
    payload_bytes = num_samples * 4
    payload_end = payload_start + payload_bytes
    if len(data) < payload_end:
        raise ValueError(
            f"Incomplete QPCM payload: expected {payload_bytes} bytes, got {len(data) - payload_start}"
        )

    samples = np.frombuffer(data, dtype="<f4", count=num_samples, offset=payload_start).copy()
    return (
        QPCMFrame(
            sample_rate=sample_rate,
            samples=samples,
            sentence_index=sentence_index,
            flags=flags,
        ),
        payload_end,
    )
