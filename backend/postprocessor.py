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


DEFAULT_LLM_ENDPOINT = "https://api.openai.com/v1/responses"
DEFAULT_LLM_MODEL = "gpt-5.4-nano"
DEFAULT_LLM_PROMPT = (
    "Слей две транскрипции одного аудио. Исправь только явные ASR-ошибки, "
    "пунктуацию и регистр. Русский бери из GigaAM, английские слова/бренды/UI "
    "из Whisper. Не добавляй факты. Верни только итоговый текст."
)


@dataclass
class PostprocessorSettings:
    enabled: bool = False
    endpoint: str = DEFAULT_LLM_ENDPOINT
    model: str = DEFAULT_LLM_MODEL
    api_key: str = ""
    prompt: str = DEFAULT_LLM_PROMPT
    timeout_sec: float = 60.0
    max_output_tokens: int = 220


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
        api_key = self.settings.api_key.strip()
        if not api_key:
            api_key = ""
        if not api_key and self._requires_api_key(self.settings.endpoint):
            raise ValueError("OpenAI API key is not set")

        if self._is_responses_endpoint(self.settings.endpoint):
            return self._call_responses_api(gigaam_text, whisper_text, api_key)

        return self._call_chat_completions(gigaam_text, whisper_text, api_key)

    def _call_responses_api(self, gigaam_text: str, whisper_text: str, api_key: str) -> str:
        payload = {
            "model": self.settings.model,
            "instructions": self.settings.prompt or DEFAULT_LLM_PROMPT,
            "input": self._user_input(gigaam_text, whisper_text),
            "max_output_tokens": self.settings.max_output_tokens,
        }
        if self.settings.model.startswith("gpt-5"):
            payload["reasoning"] = {"effort": "none"}

        response_data = self._post_json(payload, api_key)
        output_text = response_data.get("output_text")
        if isinstance(output_text, str):
            return output_text

        output = response_data.get("output") or []
        parts: list[str] = []
        for item in output:
            for content in item.get("content") or []:
                text = content.get("text")
                if isinstance(text, str):
                    parts.append(text)
        if parts:
            return "\n".join(parts)
        raise ValueError("LLM response has no output text")

    def _call_chat_completions(self, gigaam_text: str, whisper_text: str, api_key: str) -> str:
        payload = {
            "model": self.settings.model,
            "temperature": 0.0,
            "messages": [
                {"role": "system", "content": self.settings.prompt or DEFAULT_LLM_PROMPT},
                {
                    "role": "user",
                    "content": self._user_input(gigaam_text, whisper_text),
                },
            ],
            "max_tokens": self.settings.max_output_tokens,
        }
        response_data = self._post_json(payload, api_key)

        choices = response_data.get("choices") or []
        if not choices:
            raise ValueError("LLM response has no choices")

        message = choices[0].get("message") or {}
        content = message.get("content")
        if not isinstance(content, str):
            raise ValueError("LLM response has no message content")
        return content

    def _post_json(self, payload: dict, api_key: str) -> dict:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        headers = {"Content-Type": "application/json"}
        if api_key:
            headers["Authorization"] = f"Bearer {api_key}"
        http_request = request.Request(
            self.settings.endpoint,
            data=data,
            headers=headers,
            method="POST",
        )
        with request.urlopen(http_request, timeout=self.settings.timeout_sec) as response:
            return json.loads(response.read().decode("utf-8"))

    @staticmethod
    def _user_input(gigaam_text: str, whisper_text: str) -> str:
        return f"GigaAM:\n{gigaam_text}\n\nWhisper:\n{whisper_text}\n\nФинальный текст:"

    @staticmethod
    def _is_responses_endpoint(endpoint: str) -> bool:
        return endpoint.rstrip("/").endswith("/responses")

    @staticmethod
    def _requires_api_key(endpoint: str) -> bool:
        return "api.openai.com" in endpoint

    @staticmethod
    def _clean_response(text: str) -> str:
        text = re.sub(r"<think>.*?</think>", "", text, flags=re.IGNORECASE | re.DOTALL)
        return text.strip()

    @staticmethod
    def _fallback(gigaam_text: str, whisper_text: str) -> str:
        gigaam_text = gigaam_text.strip()
        whisper_text = whisper_text.strip()
        return gigaam_text or whisper_text
