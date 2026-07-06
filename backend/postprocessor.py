"""
Локальная пост-обработка транскрипций: удаление слов-паразитов и дубликатов.
LLM-слияние dual-ASR удалено в v2.1 — работало медленно и нестабильно.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field

DEFAULT_FILLER_WORDS = [
    "э-э", "эм", "ну", "вот", "значит", "как бы", "короче", "типа",
    "вообще-то", "собственно", "допустим", "получается", "понимаешь",
    "слушай", "ага", "угу", "ладно", "хорошо", "в общем", "то есть",
]


@dataclass
class CleanupSettings:
    enabled: bool = False
    filler_words: list[str] = field(default_factory=list)


class TranscriptCleaner:
    def __init__(self, settings: CleanupSettings):
        self.settings = settings

    def clean(self, text: str) -> str:
        """Удаляет слова-паразиты и дублирующиеся слова."""
        if not text or not self.settings.enabled:
            return text

        words = self.settings.filler_words if self.settings.filler_words else DEFAULT_FILLER_WORDS
        # Sort by length descending so longer phrases match before shorter substrings
        words_sorted = sorted([w.strip() for w in words if w.strip()], key=len, reverse=True)

        for filler in words_sorted:
            pattern = r'(?i)(?<!\w)' + re.escape(filler) + r'(?!\w)[,\s]*'
            text = re.sub(pattern, ' ', text)

        # Remove duplicate consecutive words
        text = re.sub(r'\b(\w+)(\s+\1)+\b', r'\1', text, flags=re.IGNORECASE)

        # Collapse spaces
        text = re.sub(r'\s+', ' ', text).strip()

        # Fix capitalization after cleanup
        if text and not text[0].isupper():
            text = text[0].upper() + text[1:]

        return text
