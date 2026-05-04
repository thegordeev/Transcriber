"""
Models Manager — скачивание, кэширование и загрузка моделей.
Поддерживает два бэкенда: Whisper MLX (Apple Silicon) и GigaAM-v3.
Модели скачиваются один раз и переиспользуются.
"""

import os
import logging
from pathlib import Path
from typing import Optional
from dataclasses import dataclass
from enum import Enum

logger = logging.getLogger(__name__)

CACHE_DIR = Path.home() / ".cache" / "gigaam"
WHISPER_CACHE_DIR = Path.home() / ".cache" / "whisper_mlx"


class ModelBackend(str, Enum):
    WHISPER_MLX = "whisper_mlx"
    GIGAAM = "gigaam"


class ModelVariant(str, Enum):
    WHISPER_LARGE_V3_TURBO = "whisper_large_v3_turbo"
    WHISPER_LARGE_V3 = "whisper_large_v3"
    V3_E2E_RNNT = "v3_e2e_rnnt"
    V3_E2E_CTC = "v3_e2e_ctc"
    V3_RNNT = "v3_rnnt"
    V3_CTC = "v3_ctc"


HF_REVISION_MAP: dict[ModelVariant, str] = {
    ModelVariant.V3_E2E_RNNT: "e2e_rnnt",
    ModelVariant.V3_E2E_CTC: "e2e_ctc",
    ModelVariant.V3_RNNT: "rnnt",
    ModelVariant.V3_CTC: "ctc",
}

WHISPER_HF_REPO: dict[ModelVariant, str] = {
    ModelVariant.WHISPER_LARGE_V3_TURBO: "mlx-community/whisper-large-v3-turbo",
    ModelVariant.WHISPER_LARGE_V3: "mlx-community/whisper-large-v3-mlx",
}

DUAL_ASR_VARIANTS: tuple[ModelVariant, ModelVariant] = (
    ModelVariant.WHISPER_LARGE_V3,
    ModelVariant.V3_E2E_RNNT,
)


@dataclass
class ModelInfo:
    variant: ModelVariant
    backend: ModelBackend
    name: str
    description: str
    has_builtin_punctuation: bool
    approximate_size_mb: int
    is_downloaded: bool = False
    is_loaded: bool = False


MODEL_REGISTRY: dict[ModelVariant, ModelInfo] = {
    ModelVariant.WHISPER_LARGE_V3_TURBO: ModelInfo(
        variant=ModelVariant.WHISPER_LARGE_V3_TURBO,
        backend=ModelBackend.WHISPER_MLX,
        name="Whisper large-v3-turbo",
        description="Лучший вариант для Apple Silicon: хорошая пунктуация, быстрое распознавание. Рекомендуется.",
        has_builtin_punctuation=True,
        approximate_size_mb=1500,
    ),
    ModelVariant.WHISPER_LARGE_V3: ModelInfo(
        variant=ModelVariant.WHISPER_LARGE_V3,
        backend=ModelBackend.WHISPER_MLX,
        name="Whisper large-v3",
        description="Полная large-v3 без turbo: точнее на сложной речи, но заметно медленнее и тяжелее.",
        has_builtin_punctuation=True,
        approximate_size_mb=3100,
    ),
    ModelVariant.V3_E2E_RNNT: ModelInfo(
        variant=ModelVariant.V3_E2E_RNNT,
        backend=ModelBackend.GIGAAM,
        name="GigaAM v3 E2E RNNT",
        description="End-to-end модель со встроенной пунктуацией и нормализацией.",
        has_builtin_punctuation=True,
        approximate_size_mb=450,
    ),
    ModelVariant.V3_E2E_CTC: ModelInfo(
        variant=ModelVariant.V3_E2E_CTC,
        backend=ModelBackend.GIGAAM,
        name="GigaAM v3 E2E CTC",
        description="End-to-end CTC-модель. Быстрее, но чуть менее точная.",
        has_builtin_punctuation=True,
        approximate_size_mb=450,
    ),
    ModelVariant.V3_RNNT: ModelInfo(
        variant=ModelVariant.V3_RNNT,
        backend=ModelBackend.GIGAAM,
        name="GigaAM v3 RNNT",
        description="Базовая RNNT-модель без пунктуации.",
        has_builtin_punctuation=False,
        approximate_size_mb=450,
    ),
    ModelVariant.V3_CTC: ModelInfo(
        variant=ModelVariant.V3_CTC,
        backend=ModelBackend.GIGAAM,
        name="GigaAM v3 CTC",
        description="Базовая CTC-модель без пунктуации.",
        has_builtin_punctuation=False,
        approximate_size_mb=450,
    ),
}


class LoadedWhisperModel:
    """Обёртка над Whisper MLX: хранит путь к скачанной модели."""

    def __init__(self, model_path: str, variant: ModelVariant):
        self.model_path = model_path
        self.variant = variant
        self.backend = ModelBackend.WHISPER_MLX


class ModelsManager:
    """Управляет скачиванием и загрузкой моделей (Whisper MLX + GigaAM)."""

    def __init__(self):
        self._active_model: Optional[ModelVariant] = None
        self._loaded_model = None
        self._loaded_models: dict[ModelVariant, object] = {}
        self._active_models: set[ModelVariant] = set()
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        WHISPER_CACHE_DIR.mkdir(parents=True, exist_ok=True)
        self._update_download_status()

    def _update_download_status(self):
        for variant, info in MODEL_REGISTRY.items():
            info.is_downloaded = self._check_model_cached(variant)

    def _check_model_cached(self, variant: ModelVariant) -> bool:
        info = MODEL_REGISTRY[variant]
        if info.backend == ModelBackend.WHISPER_MLX:
            model_dir = self._whisper_model_dir(variant)
            has_config = (model_dir / "config.json").exists()
            has_weights = (model_dir / "weights.safetensors").exists() or (
                model_dir / "weights.npz"
            ).exists()
            return has_config and has_weights

        hf_revision = HF_REVISION_MAP[variant]
        try:
            from transformers import AutoModel
            AutoModel.from_pretrained(
                "ai-sage/GigaAM-v3",
                revision=hf_revision,
                trust_remote_code=True,
                local_files_only=True,
            )
            return True
        except Exception:
            return False

    def _whisper_model_dir(self, variant: ModelVariant) -> Path:
        return WHISPER_CACHE_DIR / variant.value

    def list_models(self) -> list[dict]:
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
                "is_active": variant in self._active_models or self._active_model == variant,
            })
        return result

    def download_model(self, variant: ModelVariant) -> bool:
        info = MODEL_REGISTRY[variant]
        if info.backend == ModelBackend.WHISPER_MLX:
            return self._download_whisper(variant)
        return self._download_gigaam(variant)

    def _download_whisper(self, variant: ModelVariant) -> bool:
        repo_id = WHISPER_HF_REPO[variant]
        model_dir = self._whisper_model_dir(variant)
        logger.info(f"Скачивание Whisper-модели {variant.value} из {repo_id}...")
        try:
            from huggingface_hub import snapshot_download
            snapshot_download(repo_id=repo_id, local_dir=str(model_dir))
            MODEL_REGISTRY[variant].is_downloaded = True
            logger.info(f"Whisper-модель {variant.value} скачана в {model_dir}.")
            return True
        except Exception as e:
            logger.error(f"Ошибка скачивания Whisper-модели {variant.value}: {e}")
            return False

    def _download_gigaam(self, variant: ModelVariant) -> bool:
        hf_revision = HF_REVISION_MAP[variant]
        logger.info(f"Скачивание GigaAM-модели {variant.value} (ветка: {hf_revision})...")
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
        if variant in self._loaded_models:
            logger.info(f"Модель {variant.value} уже загружена.")
            self._active_model = variant
            self._loaded_model = self._loaded_models[variant]
            return self._loaded_models[variant]

        info = MODEL_REGISTRY[variant]
        if info.backend == ModelBackend.WHISPER_MLX:
            return self._load_whisper(variant)
        return self._load_gigaam(variant)

    def load_dual_asr_models(self):
        loaded = {}
        for variant in DUAL_ASR_VARIANTS:
            if not MODEL_REGISTRY[variant].is_downloaded:
                if not self.download_model(variant):
                    raise RuntimeError(f"Не удалось скачать модель {variant.value}")
            loaded[variant] = self.load_model(variant)
        self._active_models = set(DUAL_ASR_VARIANTS)
        self._active_model = None
        self._loaded_model = None
        return loaded

    def _load_whisper(self, variant: ModelVariant):
        model_dir = self._whisper_model_dir(variant)
        if not model_dir.exists() or not (model_dir / "config.json").exists():
            raise RuntimeError(f"Whisper-модель {variant.value} не скачана: {model_dir}")

        loaded = LoadedWhisperModel(model_path=str(model_dir), variant=variant)
        self._loaded_models[variant] = loaded
        self._loaded_model = loaded
        self._active_model = variant
        MODEL_REGISTRY[variant].is_loaded = True
        logger.info(f"Whisper-модель {variant.value} подготовлена (путь: {model_dir}).")
        return loaded

    def _load_gigaam(self, variant: ModelVariant):
        hf_revision = HF_REVISION_MAP[variant]
        logger.info(f"Загрузка GigaAM-модели {variant.value} (ветка: {hf_revision})...")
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

            self._patch_load_audio()

            self._loaded_models[variant] = model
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
        import sys
        import torch
        import soundfile as sf
        import torchaudio

        def load_audio_sf(audio_path: str, sample_rate: int = 16000):
            data, sr = sf.read(audio_path, dtype="float32")
            if data.ndim > 1:
                data = data.mean(axis=1)
            tensor = torch.from_numpy(data)
            if sr != sample_rate:
                tensor = torchaudio.functional.resample(
                    tensor.unsqueeze(0), sr, sample_rate
                ).squeeze(0)
            return tensor

        patched = 0
        for name, mod in list(sys.modules.items()):
            if "modeling_gigaam" in name and hasattr(mod, "load_audio"):
                mod.load_audio = load_audio_sf
                patched += 1
        logger.info(f"load_audio patched in {patched} module(s) — ffmpeg не нужен")

    def unload_model(self):
        for variant in list(self._loaded_models):
            MODEL_REGISTRY[variant].is_loaded = False
        self._loaded_models = {}
        self._active_models = set()
        if self._active_model is not None:
            MODEL_REGISTRY[self._active_model].is_loaded = False
        self._loaded_model = None
        self._active_model = None

        import gc
        gc.collect()
        try:
            import torch
            if torch.backends.mps.is_available():
                torch.mps.empty_cache()
        except Exception:
            pass

    def get_active_model(self):
        return self._loaded_model

    def get_loaded_model(self, variant: ModelVariant):
        return self._loaded_models.get(variant)

    def are_dual_asr_models_loaded(self) -> bool:
        return all(variant in self._loaded_models for variant in DUAL_ASR_VARIANTS)

    def get_active_variant(self) -> Optional[ModelVariant]:
        return self._active_model

    def get_active_backend(self) -> Optional[ModelBackend]:
        if self._active_model is None:
            return None
        return MODEL_REGISTRY[self._active_model].backend

    def delete_model(self, variant: ModelVariant) -> bool:
        if self._active_model == variant:
            self.unload_model()
        MODEL_REGISTRY[variant].is_downloaded = False
        logger.info(f"Модель {variant.value} помечена для удаления.")
        return True
