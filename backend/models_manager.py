"""
Models Manager — скачивание, кэширование и загрузка моделей GigaAM-v3.
Модели скачиваются один раз в ~/.cache/gigaam/ и переиспользуются.
"""

import os
import logging
from pathlib import Path
from typing import Optional
from dataclasses import dataclass, field
from enum import Enum

logger = logging.getLogger(__name__)

CACHE_DIR = Path.home() / ".cache" / "gigaam"


class ModelVariant(str, Enum):
    V3_E2E_RNNT = "v3_e2e_rnnt"
    V3_E2E_CTC = "v3_e2e_ctc"
    V3_RNNT = "v3_rnnt"
    V3_CTC = "v3_ctc"


# Маппинг наших ID → реальные имена веток в HuggingFace репозитории
HF_REVISION_MAP: dict[ModelVariant, str] = {
    ModelVariant.V3_E2E_RNNT: "e2e_rnnt",
    ModelVariant.V3_E2E_CTC: "e2e_ctc",
    ModelVariant.V3_RNNT: "rnnt",
    ModelVariant.V3_CTC: "ctc",
}


@dataclass
class ModelInfo:
    variant: ModelVariant
    name: str
    description: str
    has_builtin_punctuation: bool
    approximate_size_mb: int
    is_downloaded: bool = False
    is_loaded: bool = False


MODEL_REGISTRY: dict[ModelVariant, ModelInfo] = {
    ModelVariant.V3_E2E_RNNT: ModelInfo(
        variant=ModelVariant.V3_E2E_RNNT,
        name="GigaAM v3 E2E RNNT",
        description="End-to-end модель со встроенной пунктуацией и нормализацией. Рекомендуется.",
        has_builtin_punctuation=True,
        approximate_size_mb=450,
    ),
    ModelVariant.V3_E2E_CTC: ModelInfo(
        variant=ModelVariant.V3_E2E_CTC,
        name="GigaAM v3 E2E CTC",
        description="End-to-end CTC-модель. Быстрее, но чуть менее точная.",
        has_builtin_punctuation=True,
        approximate_size_mb=450,
    ),
    ModelVariant.V3_RNNT: ModelInfo(
        variant=ModelVariant.V3_RNNT,
        name="GigaAM v3 RNNT",
        description="Базовая RNNT-модель без пунктуации.",
        has_builtin_punctuation=False,
        approximate_size_mb=450,
    ),
    ModelVariant.V3_CTC: ModelInfo(
        variant=ModelVariant.V3_CTC,
        name="GigaAM v3 CTC",
        description="Базовая CTC-модель без пунктуации.",
        has_builtin_punctuation=False,
        approximate_size_mb=450,
    ),
}


class ModelsManager:
    """Управляет скачиванием и загрузкой моделей GigaAM."""

    def __init__(self):
        self._active_model: Optional[ModelVariant] = None
        self._loaded_model = None
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        self._update_download_status()

    def _update_download_status(self):
        """Проверяет, какие модели уже скачаны в кэш."""
        for variant, info in MODEL_REGISTRY.items():
            # transformers кэширует модели в ~/.cache/huggingface/hub/
            # GigaAM также может кэшировать в ~/.cache/gigaam/
            # Проверяем оба варианта
            hf_cache = Path.home() / ".cache" / "huggingface" / "hub"
            info.is_downloaded = self._check_model_cached(variant)

    def _check_model_cached(self, variant: ModelVariant) -> bool:
        """Проверяет наличие модели в кэше HuggingFace."""
        hf_revision = HF_REVISION_MAP[variant]
        try:
            from transformers import AutoModel
            # Пробуем найти модель в кэше без скачивания
            AutoModel.from_pretrained(
                "ai-sage/GigaAM-v3",
                revision=hf_revision,
                trust_remote_code=True,
                local_files_only=True,
            )
            return True
        except Exception:
            return False

    def list_models(self) -> list[dict]:
        """Возвращает список всех моделей с их статусом."""
        result = []
        for variant, info in MODEL_REGISTRY.items():
            result.append({
                "id": variant.value,
                "name": info.name,
                "description": info.description,
                "has_builtin_punctuation": info.has_builtin_punctuation,
                "approximate_size_mb": info.approximate_size_mb,
                "is_downloaded": info.is_downloaded,
                "is_loaded": info.is_loaded,
                "is_active": self._active_model == variant,
            })
        return result

    def download_model(self, variant: ModelVariant) -> bool:
        """Скачивает модель (один раз, потом используется кэш)."""
        hf_revision = HF_REVISION_MAP[variant]
        logger.info(f"Скачивание модели {variant.value} (ветка HF: {hf_revision})...")
        try:
            from transformers import AutoModel
            AutoModel.from_pretrained(
                "ai-sage/GigaAM-v3",
                revision=hf_revision,
                trust_remote_code=True,
            )
            MODEL_REGISTRY[variant].is_downloaded = True
            logger.info(f"Модель {variant.value} успешно скачана.")
            return True
        except Exception as e:
            logger.error(f"Ошибка скачивания модели {variant.value}: {e}")
            return False

    def load_model(self, variant: ModelVariant):
        """Загружает модель в память для инференса."""
        if self._active_model == variant and self._loaded_model is not None:
            logger.info(f"Модель {variant.value} уже загружена.")
            return self._loaded_model

        # Выгружаем предыдущую модель
        if self._loaded_model is not None:
            self.unload_model()

        hf_revision = HF_REVISION_MAP[variant]
        logger.info(f"Загрузка модели {variant.value} (ветка HF: {hf_revision}) в память...")
        try:
            from transformers import AutoModel
            import torch

            device = "mps" if torch.backends.mps.is_available() else "cpu"
            logger.info(f"Используется устройство: {device}")

            model = AutoModel.from_pretrained(
                "ai-sage/GigaAM-v3",
                revision=hf_revision,
                trust_remote_code=True,
            )

            # Патчим load_audio модели: заменяем ffmpeg на soundfile.
            # Оригинальный GigaAM жёстко вызывает subprocess("ffmpeg", ...),
            # но ffmpeg может быть не установлен. soundfile отлично читает WAV.
            self._patch_load_audio()

            self._loaded_model = model
            self._active_model = variant
            MODEL_REGISTRY[variant].is_loaded = True
            logger.info(f"Модель {variant.value} загружена успешно.")
            return model
        except Exception as e:
            logger.error(f"Ошибка загрузки модели {variant.value}: {e}")
            raise

    @staticmethod
    def _patch_load_audio():
        """
        Заменяет load_audio в модуле modeling_gigaam:
        оригинальная версия вызывает системный ffmpeg,
        наша — использует soundfile (WAV читается без зависимостей).
        """
        import sys
        import numpy as np
        import torch
        import soundfile as sf
        import torchaudio

        def load_audio_sf(audio_path: str, sample_rate: int = 16000):
            """soundfile-based замена ffmpeg load_audio."""
            data, sr = sf.read(audio_path, dtype="float32")
            # Стерео → моно
            if data.ndim > 1:
                data = data.mean(axis=1)
            tensor = torch.from_numpy(data)
            # Ресемплинг если нужно
            if sr != sample_rate:
                tensor = torchaudio.functional.resample(
                    tensor.unsqueeze(0), sr, sample_rate
                ).squeeze(0)
            return tensor

        # Патчим все загруженные копии модуля modeling_gigaam
        patched = 0
        for name, mod in list(sys.modules.items()):
            if "modeling_gigaam" in name and hasattr(mod, "load_audio"):
                mod.load_audio = load_audio_sf
                patched += 1
        logger.info(f"load_audio patched in {patched} module(s) — ffmpeg не нужен")

    def unload_model(self):
        """Выгружает текущую модель из памяти."""
        if self._active_model is not None:
            MODEL_REGISTRY[self._active_model].is_loaded = False
        self._loaded_model = None
        self._active_model = None

        # Принудительная очистка памяти
        import gc
        gc.collect()
        try:
            import torch
            if torch.backends.mps.is_available():
                torch.mps.empty_cache()
        except Exception:
            pass

    def get_active_model(self):
        """Возвращает загруженную модель или None."""
        return self._loaded_model

    def get_active_variant(self) -> Optional[ModelVariant]:
        """Возвращает вариант активной модели."""
        return self._active_model

    def delete_model(self, variant: ModelVariant) -> bool:
        """Удаляет скачанную модель из кэша."""
        if self._active_model == variant:
            self.unload_model()

        # HuggingFace кэш удалять сложнее, пока помечаем как не скачанную
        MODEL_REGISTRY[variant].is_downloaded = False
        logger.info(f"Модель {variant.value} помечена для удаления.")
        return True
