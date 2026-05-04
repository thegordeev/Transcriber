"""
FastAPI-сервер для Transcriber.
Запускается как subprocess из Swift-приложения, слушает на localhost.
"""

import os
import sys
import logging
import tempfile
import shutil
from pathlib import Path
from contextlib import asynccontextmanager


def _ensure_tool_path():
    extra_paths = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
    current = os.environ.get("PATH", "")
    parts = current.split(os.pathsep) if current else []
    for extra in extra_paths:
        if extra not in parts:
            parts.append(extra)
    os.environ["PATH"] = os.pathsep.join(parts)


_ensure_tool_path()

from fastapi import FastAPI, UploadFile, File, HTTPException
from fastapi.responses import JSONResponse
from pydantic import BaseModel

from models_manager import ModelsManager, ModelVariant, MODEL_REGISTRY
from transcriber import Transcriber

# Настройка логирования
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger(__name__)

# Глобальные объекты
models_manager = ModelsManager()
transcriber = Transcriber(models_manager)

# Порт по умолчанию (Swift-приложение может передать другой через аргумент)
DEFAULT_PORT = 19876


@asynccontextmanager
async def lifespan(app: FastAPI):
    """Загружаем модель по умолчанию при старте."""
    logger.info("Transcriber backend запускается...")

    # Пробуем загрузить модель по умолчанию
    default_variant = ModelVariant.WHISPER_LARGE_V3_TURBO
    try:
        models_manager.download_model(default_variant)
        models_manager.load_model(default_variant)
        logger.info(f"Модель {default_variant.value} готова к работе.")
    except Exception as e:
        logger.warning(f"Не удалось загрузить модель при старте: {e}")
        logger.warning("Модель будет загружена при первом запросе.")

    yield

    # Cleanup
    logger.info("Завершение работы backend...")
    models_manager.unload_model()


app = FastAPI(
    title="Transcriber Backend",
    version="1.0.0",
    lifespan=lifespan,
)


# === Pydantic модели ===

class TranscriptionResponse(BaseModel):
    text: str
    duration_ms: int
    audio_duration_sec: float


class ModelResponse(BaseModel):
    id: str
    name: str
    description: str
    has_builtin_punctuation: bool
    approximate_size_mb: int
    is_downloaded: bool
    is_loaded: bool
    is_active: bool


class StatusResponse(BaseModel):
    status: str
    active_model: str | None
    model_loaded: bool


class ErrorResponse(BaseModel):
    error: str
    detail: str


# === Endpoints ===

@app.get("/health")
async def health():
    """Health check."""
    active = models_manager.get_active_variant()
    return StatusResponse(
        status="ok",
        active_model=active.value if active else None,
        model_loaded=models_manager.get_active_model() is not None,
    )


@app.post("/transcribe", response_model=TranscriptionResponse)
async def transcribe_audio(file: UploadFile = File(...)):
    """
    Принимает аудиофайл (WAV), возвращает распознанный текст.
    Поддерживает записи до 20 минут — длинные аудио дробятся автоматически.
    """
    if models_manager.get_active_model() is None:
        raise HTTPException(
            status_code=503,
            detail="Модель не загружена. Активируйте модель через /models/{model_id}/activate",
        )

    # Сохраняем загруженный файл во временную директорию
    suffix = Path(file.filename).suffix if file.filename else ".wav"
    with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as tmp:
        shutil.copyfileobj(file.file, tmp)
        tmp_path = tmp.name

    try:
        result = transcriber.transcribe_file(tmp_path)
        return TranscriptionResponse(**result)
    except Exception as e:
        logger.error(f"Ошибка транскрипции: {e}", exc_info=True)
        raise HTTPException(status_code=500, detail=str(e))
    finally:
        # Удаляем временный файл
        try:
            os.unlink(tmp_path)
        except OSError:
            pass


@app.get("/models", response_model=list[ModelResponse])
async def list_models():
    """Список всех доступных моделей и их статус."""
    return models_manager.list_models()


@app.post("/models/{model_id}/download")
async def download_model(model_id: str):
    """Скачивает модель (если ещё не скачана)."""
    try:
        variant = ModelVariant(model_id)
    except ValueError:
        raise HTTPException(status_code=404, detail=f"Модель '{model_id}' не найдена.")

    if MODEL_REGISTRY[variant].is_downloaded:
        return {"status": "already_downloaded", "model_id": model_id}

    success = models_manager.download_model(variant)
    if success:
        return {"status": "downloaded", "model_id": model_id}
    else:
        raise HTTPException(status_code=500, detail="Ошибка скачивания модели.")


@app.post("/models/{model_id}/activate")
async def activate_model(model_id: str):
    """Активирует (загружает в память) указанную модель."""
    try:
        variant = ModelVariant(model_id)
    except ValueError:
        raise HTTPException(status_code=404, detail=f"Модель '{model_id}' не найдена.")

    # Скачиваем если нужно
    if not MODEL_REGISTRY[variant].is_downloaded:
        success = models_manager.download_model(variant)
        if not success:
            raise HTTPException(status_code=500, detail="Не удалось скачать модель.")

    try:
        models_manager.load_model(variant)
        return {"status": "activated", "model_id": model_id}
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))


@app.delete("/models/{model_id}")
async def delete_model(model_id: str):
    """Удаляет скачанную модель."""
    try:
        variant = ModelVariant(model_id)
    except ValueError:
        raise HTTPException(status_code=404, detail=f"Модель '{model_id}' не найдена.")

    success = models_manager.delete_model(variant)
    if success:
        return {"status": "deleted", "model_id": model_id}
    else:
        raise HTTPException(status_code=500, detail="Ошибка удаления модели.")


def main():
    """Точка входа для запуска сервера."""
    import uvicorn

    port = DEFAULT_PORT
    if len(sys.argv) > 1:
        try:
            port = int(sys.argv[1])
        except ValueError:
            pass

    logger.info(f"Запуск сервера на порту {port}")
    uvicorn.run(
        app,
        host="127.0.0.1",
        port=port,
        log_level="info",
        access_log=False,
    )


if __name__ == "__main__":
    main()
