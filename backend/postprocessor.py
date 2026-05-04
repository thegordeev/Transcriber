"""
LLM post-processing for dual-ASR transcripts.
Uses an OpenAI-compatible chat completions endpoint and falls back safely.
"""

from __future__ import annotations

import json
import logging
import re
from dataclasses import dataclass
from urllib import error, request

logger = logging.getLogger(__name__)


DEFAULT_LLM_ENDPOINT = "http://127.0.0.1:11434/v1/chat/completions"
DEFAULT_LLM_MODEL = "qwen3:14b"
DEFAULT_LLM_PROMPT = """Ты редактор транскрипции. У тебя есть два результата распознавания одного и того же аудио.

Задача:
- собрать один финальный текст;
- сохранить смысл сказанного;
- исправить только очевидные ошибки распознавания речи;
- восстановить пунктуацию и капитализацию;
- сохранить английские слова, названия продуктов, сайтов, приложений и UI-тексты на английском;
- не переводить английские вставки на русский;
- не добавлять факты, которых нет в вариантах;
- если варианты конфликтуют, предпочитай GigaAM для русского текста и Whisper для английских слов, брендов и коротких UI-фраз.

Верни только финальный текст без комментариев."""


@dataclass
class PostprocessorSettings:
    enabled: bool = False
    endpoint: str = DEFAULT_LLM_ENDPOINT
    model: str = DEFAULT_LLM_MODEL
    prompt: str = DEFAULT_LLM_PROMPT
    timeout_sec: float = 60.0


@dataclass
class PostprocessorResult:
    text: str
    used_llm: bool
    error: str | None = None


class TranscriptPostprocessor:
    def __init__(self, settings: PostprocessorSettings):
        self.settings = settings

    def merge(self, gigaam_text: str, whisper_text: str) -> PostprocessorResult:
        if not self.settings.enabled:
            return PostprocessorResult(
                text=self._fallback(gigaam_text, whisper_text),
                used_llm=False,
                error=None,
            )

        try:
            final_text = self._call_llm(gigaam_text, whisper_text)
        except Exception as exc:
            logger.warning("LLM postprocessor failed, using fallback: %s", exc)
            return PostprocessorResult(
                text=self._fallback(gigaam_text, whisper_text),
                used_llm=False,
                error=str(exc),
            )

        final_text = self._clean_response(final_text)
        if not final_text:
            return PostprocessorResult(
                text=self._fallback(gigaam_text, whisper_text),
                used_llm=False,
                error="LLM вернула пустой текст",
            )
        return PostprocessorResult(text=final_text, used_llm=True, error=None)

    def health_check(self) -> PostprocessorResult:
        if not self.settings.enabled:
            return PostprocessorResult(text="LLM выключена", used_llm=False, error=None)

        try:
            text = self._call_llm("тест", "test")
        except Exception as exc:
            return PostprocessorResult(text="", used_llm=False, error=str(exc))
        return PostprocessorResult(text=text, used_llm=True, error=None)

    def _call_llm(self, gigaam_text: str, whisper_text: str) -> str:
        payload = {
            "model": self.settings.model,
            "temperature": 0.0,
            "messages": [
                {"role": "system", "content": self.settings.prompt or DEFAULT_LLM_PROMPT},
                {
                    "role": "user",
                    "content": (
                        "GigaAM:\n"
                        f"{gigaam_text}\n\n"
                        "Whisper:\n"
                        f"{whisper_text}\n\n"
                        "Финальный текст:"
                    ),
                },
            ],
        }
        data = json.dumps(payload).encode("utf-8")
        http_request = request.Request(
            self.settings.endpoint,
            data=data,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with request.urlopen(http_request, timeout=self.settings.timeout_sec) as response:
            response_data = json.loads(response.read().decode("utf-8"))

        choices = response_data.get("choices") or []
        if not choices:
            raise ValueError("LLM response has no choices")

        message = choices[0].get("message") or {}
        content = message.get("content")
        if not isinstance(content, str):
            raise ValueError("LLM response has no message content")
        return content

    @staticmethod
    def _clean_response(text: str) -> str:
        text = re.sub(r"<think>.*?</think>", "", text, flags=re.IGNORECASE | re.DOTALL)
        return text.strip()

    @staticmethod
    def _fallback(gigaam_text: str, whisper_text: str) -> str:
        gigaam_text = gigaam_text.strip()
        whisper_text = whisper_text.strip()
        return gigaam_text or whisper_text
