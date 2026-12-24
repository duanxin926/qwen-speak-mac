"""Smart Markdown noise cleaning and natural semantic sentence segmentation."""

from __future__ import annotations

import re
from typing import List

# Fenced code block delimiter lines like ```python or ~~~bash
_RE_CODE_FENCE = re.compile(r"^[ \t]*(?:```|~~~)[^\n]*$", re.MULTILINE)
# Markdown image ![alt](url) -> keep alt if meaningful, else remove
_RE_MD_IMAGE = re.compile(r"!\[([^\]]*)\]\([^)]+\)")
# Markdown link [text](url) -> keep text
_RE_MD_LINK = re.compile(r"\[([^\]]+)\]\((?:https?://|mailto:|/)[^)]+\)")
# Bare URLs (http/https/ftp)
_RE_BARE_URL = re.compile(r"https?://[^\s<>\"'\]\)）]+", re.IGNORECASE)
# Markdown headings (### Title -> Title)
_RE_HEADING = re.compile(r"^[ \t]{0,3}#{1,6}[ \t]+", re.MULTILINE)
# Markdown blockquotes (> quote -> quote)
_RE_BLOCKQUOTE = re.compile(r"^[ \t]*>[ \t]?", re.MULTILINE)
# Markdown bullet / task list markers (- item, * item, + item, - [x] item)
_RE_BULLET_LIST = re.compile(
    r"^[ \t]*(?:[-*+][ \t]+(?:\[[ xX]\][ \t]+)?)", re.MULTILINE
)
# Horizontal rules (---, ***, ___)
_RE_HR = re.compile(r"^[ \t]*(?:[-*_][ \t]*){3,}$", re.MULTILINE)
# Inline code backticks `code` -> code
_RE_INLINE_CODE = re.compile(r"`([^`\n]+)`")
# Bold/italic wrappers **text**, __text__, *text*, ~~text~~
_RE_BOLD_STAR = re.compile(r"\*\*([^\*\n]+)\*\*")
_RE_BOLD_UNDER = re.compile(r"__([^_\n]+)__")
_RE_STRIKE = re.compile(r"~~([^~\n]+)~~")
# HTML tags (simple strip)
_RE_HTML_TAG = re.compile(r"</?[a-zA-Z][a-zA-Z0-9-]*(?:\s+[^>]*)?>")
# Collapse repeated spaces/tabs on a line
_RE_SPACES = re.compile(r"[ \t]+")
# Collapse excessive blank lines
_RE_MULTI_NEWLINE = re.compile(r"\n{2,}")

# Sentence boundary regex: Chinese/English terminal punctuation + optional closing quotes/brackets
_RE_SENTENCE_SPLIT = re.compile(
    r"(?<=[。！？；!?;\.])(?:[”’\"'）\)\]]*)(?:\s+|(?=\S))"
)
# Secondary split for overly long clauses at commas/colons/semicolons
_RE_CLAUSE_SPLIT = re.compile(r"(?<=[，,：:、])\s*")

# Protect decimal numbers (3.14), version numbers (v0.6.13), and domain/filename dots (QwenSpeak.app)
_RE_PROTECTED_DOT = re.compile(r"(?<=[A-Za-z0-9])\.(?=[A-Za-z0-9])")
_DOT_PLACEHOLDER = "\uE000"


def clean_text(raw: str) -> str:
    """Clean Markdown / web noise while preserving Chinese, English, numbers, and natural punctuation."""
    if not raw:
        return ""

    text = raw.replace("\r\n", "\n").replace("\r", "\n")

    # Remove fenced code markers (keep code content readable or concise; strip delimiter lines)
    text = _RE_CODE_FENCE.sub("", text)
    # Remove horizontal rules
    text = _RE_HR.sub("\n", text)
    # Markdown images & links
    text = _RE_MD_IMAGE.sub(lambda m: m.group(1).strip(), text)
    text = _RE_MD_LINK.sub(lambda m: m.group(1), text)
    # Replace bare URLs with a brief pause (comma/space) or remove
    text = _RE_BARE_URL.sub(" ", text)
    # Strip Markdown headings, blockquotes, list markers
    text = _RE_HEADING.sub("", text)
    text = _RE_BLOCKQUOTE.sub("", text)
    text = _RE_BULLET_LIST.sub("", text)
    # Unwrap inline formatting
    text = _RE_INLINE_CODE.sub(r"\1", text)
    text = _RE_BOLD_STAR.sub(r"\1", text)
    text = _RE_BOLD_UNDER.sub(r"\1", text)
    text = _RE_STRIKE.sub(r"\1", text)
    # Strip simple HTML tags
    text = _RE_HTML_TAG.sub("", text)

    # Normalize whitespace line by line
    lines = []
    for line in text.split("\n"):
        cleaned_line = _RE_SPACES.sub(" ", line).strip()
        if cleaned_line:
            lines.append(cleaned_line)

    result = "\n".join(lines)
    result = _RE_MULTI_NEWLINE.sub("\n", result).strip()
    return result


def _split_long_sentence(sentence: str, max_chars: int) -> List[str]:
    """Split a sentence exceeding max_chars at natural commas/pauses."""
    if len(sentence) <= max_chars:
        return [sentence]

    clauses = [c.strip() for c in _RE_CLAUSE_SPLIT.split(sentence) if c.strip()]
    if len(clauses) <= 1:
        # Fallback: hard split on spaces if English, or fixed width for continuous CJK
        return _hard_split(sentence, max_chars)

    chunks: List[str] = []
    current = ""
    for clause in clauses:
        if not current:
            current = clause
        elif len(current) + len(clause) + 1 <= max_chars:
            sep = " " if _needs_space(current, clause) else ""
            current = f"{current}{sep}{clause}"
        else:
            chunks.extend(_hard_split(current, max_chars))
            current = clause
    if current:
        chunks.extend(_hard_split(current, max_chars))
    return chunks


def _hard_split(text: str, max_chars: int) -> List[str]:
    if len(text) <= max_chars:
        return [text]
    out: List[str] = []
    remaining = text.strip()
    while len(remaining) > max_chars:
        # Try to find a space near the limit for English text
        split_at = remaining.rfind(" ", max_chars // 2, max_chars + 1)
        if split_at == -1:
            split_at = max_chars
        piece = remaining[:split_at].strip()
        if piece:
            out.append(piece)
        remaining = remaining[split_at:].strip()
    if remaining:
        out.append(remaining)
    return out


def _needs_space(left: str, right: str) -> bool:
    if not left or not right:
        return False
    return left[-1].isascii() and left[-1].isalnum() and right[0].isascii() and right[0].isalnum()


def _has_speakable_content(text: str) -> bool:
    """Return True if text contains at least one alphanumeric or CJK character."""
    for ch in text:
        if ch.isalnum() or ("\u4e00" <= ch <= "\u9fff") or ("\u3040" <= ch <= "\u30ff") or ("\uac00" <= ch <= "\ud7af"):
            return True
    return False


def split_sentences(text: str, max_chars: int = 90) -> List[str]:
    """Clean text and segment into natural speakable sentences for low-latency TTS streaming."""
    cleaned = clean_text(text)
    if not cleaned:
        return []

    sentences: List[str] = []
    for paragraph in cleaned.split("\n"):
        paragraph = paragraph.strip()
        if not paragraph:
            continue

        # Protect dots inside decimals, versions, and filenames (e.g. 0.6B, QwenSpeak.app)
        protected = _RE_PROTECTED_DOT.sub(_DOT_PLACEHOLDER, paragraph)
        raw_parts = _RE_SENTENCE_SPLIT.split(protected)
        for part in raw_parts:
            restored = part.replace(_DOT_PLACEHOLDER, ".").strip()
            if not restored or not _has_speakable_content(restored):
                continue
            if len(restored) > max_chars:
                for sub in _split_long_sentence(restored, max_chars):
                    if _has_speakable_content(sub):
                        sentences.append(sub)
            else:
                sentences.append(restored)

    return sentences
