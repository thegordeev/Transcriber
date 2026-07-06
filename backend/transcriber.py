"""
Transcriber — ядро распознавания речи.
Обрабатывает аудиофайлы через GigaAM-v3, включая длинные записи (до 20 минут).
"""

import os
import json
import logging
import tempfile
import time
import uuid
from pathlib import Path
from typing import Optional
from concurrent.futures import ThreadPoolExecutor, as_completed
from urllib import request

import soundfile as sf
import numpy as np

from models_manager import DUAL_ASR_VARIANTS, ModelsManager, ModelVariant, LoadedWhisperModel
from postprocessor import PostprocessorSettings, TranscriptPostprocessor

logger = logging.getLogger(__name__)

# Максимальная длина сегмента для модели (25 секунд)
MAX_SEGMENT_SECONDS = 25
# Частота дискретизации для GigaAM
SAMPLE_RATE = 16000
OPENAI_TRANSCRIBE_ENDPOINT = "https://api.openai.com/v1/audio/transcriptions"
OPENAI_TRANSCRIBE_MODEL = "gpt-4o-transcribe"
OPENAI_MAX_UPLOAD_BYTES = 24 * 1024 * 1024


class Transcriber:
    """Сервис распознавания речи на базе GigaAM-v3."""

    def __init__(self, models_manager: ModelsManager):
        self.models_manager = models_manager
        self._executor = ThreadPoolExecutor(max_workers=4)

    def transcribe_file(
        self,
        audio_path: str,
        postprocessor_settings: Optional[PostprocessorSettings] = None,
        asr_mode: str = "dual",
    ) -> dict:
        """
        Распознаёт аудиофайл. Для длинных записей автоматически
        дробит на сегменты и обрабатывает параллельно.

        Returns:
            {"text": str, "duration_ms": int, "audio_duration_sec": float}
        """
        start_time = time.time()
        effective_audio_path = audio_path
        settings = postprocessor_settings or PostprocessorSettings(enabled=False)

        whisper_model = None
        gigaam_model = None
        if asr_mode in ("dual", "whisper", "gigaam"):
            whisper_model = self.models_manager.get_loaded_model(ModelVariant.WHISPER_LARGE_V3)
            gigaam_model = self.models_manager.get_loaded_model(ModelVariant.V3_E2E_RNNT)
        if asr_mode in ("dual", "whisper") and whisper_model is None:
            raise RuntimeError("Whisper модель не загружена. Перезапустите приложение.")
        if asr_mode in ("dual", "gigaam") and gigaam_model is None:
            raise RuntimeError("GigaAM модель не загружена. Перезапустите приложение.")
        if asr_mode not in ("dual", "whisper", "gigaam", "openai"):
            raise ValueError(f"Неизвестный режим ASR: {asr_mode}")

        try:
            audio_data, sr = sf.read(audio_path)
            if len(audio_data.shape) > 1:
                audio_data = audio_data.mean(axis=1)
            if len(audio_data) == 0:
                raise ValueError("Записанный WAV-файл пустой.")
            audio_data = audio_data.astype(np.float32, copy=False)

            original_duration_sec = len(audio_data) / sr
            audio_data, trim_info = self._trim_non_speech_edges(audio_data, sr)
            audio_duration_sec = len(audio_data) / sr
            if trim_info["changed"]:
                effective_audio_path = self._write_temp_wav(audio_data, sr)

            rms = float(np.sqrt(np.mean(audio_data ** 2)))
            peak = float(np.max(np.abs(audio_data)))
            logger.info(
                f"Аудио: {original_duration_sec:.1f}s → {audio_duration_sec:.1f}s, sr={sr}, "
                f"frames={len(audio_data)}, RMS={rms:.4f}, peak={peak:.4f}, "
                f"trim_start={trim_info['start_sec']:.2f}s, trim_end={trim_info['end_sec']:.2f}s"
            )

            if asr_mode == "openai":
                openai_text = self._transcribe_openai(effective_audio_path, audio_data, sr, settings)
                logger.info("OpenAI GPT-4o Transcribe transcript: '%s...'", openai_text[:100])
                gigaam_text = openai_text
                whisper_text = ""
            elif asr_mode in ("dual", "whisper"):
                whisper_text = self._transcribe_whisper(effective_audio_path, whisper_model)
                logger.info("Whisper transcript: '%s...'", whisper_text[:100])

                # GigaAM транскрипция (если нужна)
                if asr_mode == "dual":
                    if sr != SAMPLE_RATE:
                        gigaam_audio_data = self._resample(audio_data, sr, SAMPLE_RATE)
                        gigaam_sr = SAMPLE_RATE
                    else:
                        gigaam_audio_data = audio_data
                        gigaam_sr = sr

                    if audio_duration_sec <= MAX_SEGMENT_SECONDS:
                        gigaam_text = self._transcribe_short(effective_audio_path, gigaam_model)
                    else:
                        gigaam_text = self._transcribe_long(
                            effective_audio_path,
                            gigaam_audio_data,
                            gigaam_sr,
                            audio_duration_sec,
                            gigaam_model,
                        )
                    logger.info("GigaAM transcript: '%s...'", gigaam_text[:100])
                else:
                    gigaam_text = ""
            elif asr_mode == "gigaam":
                whisper_text = ""
                if sr != SAMPLE_RATE:
                    gigaam_audio_data = self._resample(audio_data, sr, SAMPLE_RATE)
                    gigaam_sr = SAMPLE_RATE
                else:
                    gigaam_audio_data = audio_data
                    gigaam_sr = sr

                if audio_duration_sec <= MAX_SEGMENT_SECONDS:
                    gigaam_text = self._transcribe_short(effective_audio_path, gigaam_model)
                else:
                    gigaam_text = self._transcribe_long(
                        effective_audio_path,
                        gigaam_audio_data,
                        gigaam_sr,
                        audio_duration_sec,
                        gigaam_model,
                    )
                logger.info("GigaAM transcript: '%s...'", gigaam_text[:100])
            else:
                whisper_text = ""
                gigaam_text = ""

            logger.info("ASR mode: %s", asr_mode)

            postprocessor_result = TranscriptPostprocessor(settings).merge(
                gigaam_text=gigaam_text,
                whisper_text=whisper_text,
            )
            text = postprocessor_result.text
        finally:
            if effective_audio_path != audio_path:
                try:
                    os.unlink(effective_audio_path)
                except OSError:
                    pass

        text = self._postprocess(text)
        if not text.strip():
            raise ValueError("Распознавание не вернуло текст. Проверьте выбранный микрофон и уровень сигнала.")

        elapsed_ms = int((time.time() - start_time) * 1000)
        logger.info(f"Распознавание завершено за {elapsed_ms}ms: '{text[:100]}...'")

        return {
            "text": text,
            "duration_ms": elapsed_ms,
            "audio_duration_sec": round(audio_duration_sec, 1),
            "postprocessor_used": postprocessor_result.used_llm,
            "postprocessor_error": postprocessor_result.error,
            "asr_mode": asr_mode,
        }

    def _transcribe_whisper(self, audio_path: str, model: LoadedWhisperModel) -> str:
        """Распознавание через Whisper MLX. Модель сама разбивает длинное аудио."""
        import mlx_whisper
        logger.info(f"Whisper MLX: транскрибация через {model.model_path}")
        result = mlx_whisper.transcribe(
            audio_path,
            path_or_hf_repo=model.model_path,
            language="ru",
            task="transcribe",
            verbose=False,
            word_timestamps=False,
            fp16=True,
            temperature=0.0,
            compression_ratio_threshold=2.4,
            logprob_threshold=-1.0,
            no_speech_threshold=0.6,
            condition_on_previous_text=False,
            hallucination_silence_threshold=1.0,
        )
        text = result.get("text", "") if isinstance(result, dict) else str(result)
        return text.strip()

    def _transcribe_openai(
        self,
        audio_path: str,
        audio_data: np.ndarray,
        sr: int,
        settings: PostprocessorSettings,
    ) -> str:
        api_key = settings.api_key.strip() or os.environ.get("OPENAI_API_KEY", "").strip()
        if not api_key:
            raise RuntimeError("OpenAI API key is required for GPT-4o Transcribe.")

        upload_path = audio_path
        temp_upload_path = None
        try:
            if os.path.getsize(upload_path) > OPENAI_MAX_UPLOAD_BYTES:
                temp_upload_path = self._write_temp_flac(audio_data, sr)
                upload_path = temp_upload_path
                if os.path.getsize(upload_path) > OPENAI_MAX_UPLOAD_BYTES:
                    raise RuntimeError("Аудиофайл больше лимита OpenAI 25 MB даже после FLAC-сжатия.")

            response_data = self._post_openai_transcription(upload_path, api_key)
            text = response_data.get("text")
            if not isinstance(text, str):
                raise ValueError("OpenAI transcription response has no text")
            return text.strip()
        finally:
            if temp_upload_path:
                try:
                    os.unlink(temp_upload_path)
                except OSError:
                    pass

    def _post_openai_transcription(self, audio_path: str, api_key: str) -> dict:
        boundary = f"----TranscriberBoundary{uuid.uuid4().hex}"
        filename = Path(audio_path).name
        content_type = "audio/flac" if filename.lower().endswith(".flac") else "audio/wav"
        with open(audio_path, "rb") as audio_file:
            audio_bytes = audio_file.read()

        body = b"".join([
            self._multipart_field(boundary, "model", OPENAI_TRANSCRIBE_MODEL),
            self._multipart_field(boundary, "response_format", "json"),
            self._multipart_field(
                boundary,
                "prompt",
                "Russian speech may contain English product names, app names, UI labels, and model names.",
            ),
            self._multipart_file(boundary, "file", filename, content_type, audio_bytes),
            f"--{boundary}--\r\n".encode("utf-8"),
        ])

        http_request = request.Request(
            OPENAI_TRANSCRIBE_ENDPOINT,
            data=body,
            headers={
                "Authorization": f"Bearer {api_key}",
                "Content-Type": f"multipart/form-data; boundary={boundary}",
            },
            method="POST",
        )
        with request.urlopen(http_request, timeout=120) as response:
            return json.loads(response.read().decode("utf-8"))

    @staticmethod
    def _multipart_field(boundary: str, name: str, value: str) -> bytes:
        return (
            f"--{boundary}\r\n"
            f'Content-Disposition: form-data; name="{name}"\r\n\r\n'
            f"{value}\r\n"
        ).encode("utf-8")

    @staticmethod
    def _multipart_file(boundary: str, name: str, filename: str, content_type: str, data: bytes) -> bytes:
        header = (
            f"--{boundary}\r\n"
            f'Content-Disposition: form-data; name="{name}"; filename="{filename}"\r\n'
            f"Content-Type: {content_type}\r\n\r\n"
        ).encode("utf-8")
        return header + data + b"\r\n"

    def _write_temp_wav(self, audio_data: np.ndarray, sr: int) -> str:
        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as f:
            sf.write(f.name, audio_data, sr)
            return f.name

    def _write_temp_flac(self, audio_data: np.ndarray, sr: int) -> str:
        with tempfile.NamedTemporaryFile(suffix=".flac", delete=False) as f:
            sf.write(f.name, audio_data, sr, format="FLAC")
            return f.name

    def _trim_non_speech_edges(self, audio_data: np.ndarray, sr: int) -> tuple[np.ndarray, dict]:
        """Обрезает тишину по краям, чтобы ASR не додумывал слова на хвосте записи."""
        if len(audio_data) < int(sr * 0.25):
            return audio_data, {"changed": False, "start_sec": 0.0, "end_sec": 0.0}

        frame_size = max(1, int(sr * 0.03))
        hop = max(1, int(sr * 0.01))
        frame_starts = np.arange(0, max(1, len(audio_data) - frame_size + 1), hop)
        if len(frame_starts) == 0:
            return audio_data, {"changed": False, "start_sec": 0.0, "end_sec": 0.0}

        rms_values = np.array([
            np.sqrt(np.mean(audio_data[start:start + frame_size] ** 2))
            for start in frame_starts
        ])
        peak = float(np.max(np.abs(audio_data)))
        if peak < 0.001:
            return audio_data, {"changed": False, "start_sec": 0.0, "end_sec": 0.0}

        noise_floor = float(np.percentile(rms_values, 20))
        threshold = min(0.025, max(0.0025, noise_floor * 3.0, peak * 0.015))
        speech_frames = np.flatnonzero(rms_values > threshold)
        if len(speech_frames) == 0:
            return audio_data, {"changed": False, "start_sec": 0.0, "end_sec": 0.0}

        padding_start = int(sr * 0.20)
        padding_end = int(sr * 0.25)
        start_sample = max(0, int(frame_starts[speech_frames[0]]) - padding_start)
        end_sample = min(
            len(audio_data),
            int(frame_starts[speech_frames[-1]]) + frame_size + padding_end,
        )

        min_duration = int(sr * 0.35)
        if end_sample - start_sample < min_duration:
            return audio_data, {"changed": False, "start_sec": 0.0, "end_sec": 0.0}

        changed = start_sample > 0 or end_sample < len(audio_data)
        trimmed = audio_data[start_sample:end_sample] if changed else audio_data
        return trimmed, {
            "changed": changed,
            "start_sec": start_sample / sr,
            "end_sec": (len(audio_data) - end_sample) / sr,
        }

    def _transcribe_short(self, audio_path: str, model) -> str:
        """Распознавание коротких аудио (до 25 сек) — один вызов модели."""
        try:
            result = model.transcribe(audio_path)
            if isinstance(result, list):
                return " ".join(result)
            return str(result)
        except Exception as e:
            logger.error(f"Ошибка распознавания: {e}")
            raise

    def _transcribe_long(self, audio_path: str, audio_data: np.ndarray,
                         sr: int, total_duration: float, model) -> str:
        """
        Распознавание длинных аудио (> 25 сек).
        Пробуем transcribe_longform, если не получится — дробим вручную.
        """
        # Сначала пробуем встроенный longform (требует pyannote)
        try:
            result = model.transcribe_longform(audio_path)
            if isinstance(result, list):
                return " ".join(r if isinstance(r, str) else str(r) for r in result)
            return str(result)
        except Exception as e:
            logger.warning(f"transcribe_longform недоступен ({e}), дробим вручную.")

        # Fallback: дробим на сегменты и обрабатываем параллельно
        return self._transcribe_chunked(audio_data, sr, model)

    def _transcribe_chunked(self, audio_data: np.ndarray, sr: int, model) -> str:
        """Дробит аудио на сегменты по 25 сек с перекрытием и обрабатывает."""
        overlap_sec = 1  # 1 секунда перекрытия между сегментами
        segment_samples = MAX_SEGMENT_SECONDS * sr
        overlap_samples = overlap_sec * sr
        step = segment_samples - overlap_samples

        segments = []
        pos = 0
        idx = 0
        while pos < len(audio_data):
            end = min(pos + segment_samples, len(audio_data))
            segment = audio_data[pos:end]

            # Минимальная длина сегмента — 0.5 сек
            if len(segment) >= sr * 0.5:
                segments.append((idx, segment))
            idx += 1
            pos += step

        logger.info(f"Разбито на {len(segments)} сегментов")

        # Обрабатываем сегменты
        results = [None] * len(segments)
        for seg_idx, segment_data in segments:
            text = self._transcribe_segment(segment_data, sr, seg_idx, model)
            results[seg_idx] = text

        # Собираем результат, убирая дубликаты на стыках
        final_parts = []
        for i, text in enumerate(results):
            if text is None:
                continue
            if i > 0 and final_parts:
                # Простая дедупликация: если конец предыдущего совпадает с началом текущего
                text = self._remove_overlap(final_parts[-1], text)
            final_parts.append(text)

        return " ".join(p for p in final_parts if p.strip())

    def _transcribe_segment(self, audio_data: np.ndarray, sr: int, seg_idx: int, model) -> str:
        """Распознаёт один сегмент аудио."""
        # Сохраняем сегмент во временный файл
        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as f:
            sf.write(f.name, audio_data, sr)
            tmp_path = f.name

        try:
            result = model.transcribe(tmp_path)
            text = " ".join(result) if isinstance(result, list) else str(result)
            logger.debug(f"Сегмент {seg_idx}: '{text[:50]}...'")
            return text
        except Exception as e:
            logger.error(f"Ошибка распознавания сегмента {seg_idx}: {e}")
            return ""
        finally:
            os.unlink(tmp_path)

    def _remove_overlap(self, prev_text: str, curr_text: str) -> str:
        """Удаляет дублированные слова на стыке сегментов."""
        prev_words = prev_text.split()
        curr_words = curr_text.split()

        if not prev_words or not curr_words:
            return curr_text

        # Ищем перекрытие (до 5 слов)
        max_overlap = min(5, len(prev_words), len(curr_words))
        for overlap_len in range(max_overlap, 0, -1):
            if prev_words[-overlap_len:] == curr_words[:overlap_len]:
                return " ".join(curr_words[overlap_len:])

        return curr_text

    def _resample(self, audio: np.ndarray, orig_sr: int, target_sr: int) -> np.ndarray:
        """Ресемплинг аудио к целевой частоте."""
        try:
            import torchaudio
            import torch
            tensor = torch.FloatTensor(audio).unsqueeze(0)
            resampled = torchaudio.functional.resample(tensor, orig_sr, target_sr)
            return resampled.squeeze(0).numpy()
        except ImportError:
            # Fallback через numpy интерполяцию
            duration = len(audio) / orig_sr
            target_length = int(duration * target_sr)
            indices = np.linspace(0, len(audio) - 1, target_length)
            return np.interp(indices, np.arange(len(audio)), audio)

    def _postprocess(self, text: str) -> str:
        """Базовая пост-обработка текста."""
        if not text:
            return text

        # Убираем множественные пробелы
        import re
        text = re.sub(r'\s+', ' ', text).strip()

        # Капитализация первой буквы
        if text and text[0].islower():
            text = text[0].upper() + text[1:]

        # Капитализация после точки/!/?
        text = re.sub(r'([.!?])\s+([a-zа-яё])', lambda m: m.group(1) + ' ' + m.group(2).upper(), text)

        # Убираем пробелы перед знаками препинания
        text = re.sub(r'\s+([,.!?;:])', r'\1', text)

        # Добавляем точку в конце если нет знака препинания
        if text and text[-1] not in '.!?…':
            text += '.'

        return text
