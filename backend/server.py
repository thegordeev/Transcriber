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

from fastapi import FastAPI, UploadFile, File, Form, HTTPException
from fastapi.responses import JSONResponse
from pydantic import BaseModel

from models_manager import DUAL_ASR_VARIANTS, ModelsManager, ModelVariant, MODEL_REGISTRY
from postprocessor import (
    DEFAULT_LLM_ENDPOINT,
    DEFAULT_LLM_MODEL,
    DEFAULT_LLM_PROMPT,
    PostprocessorSettings,
    TranscriptPostprocessor,
)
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

    try:
        models_manager.load_dual_asr_models()
        logger.info("Dual-ASR модели готовы к работе: %s", [v.value for v in DUAL_ASR_VARIANTS])
    except Exception as e:
        logger.warning(f"Не удалось загрузить dual-ASR модели при старте: {e}")
        logger.warning("Модели будут загружены при следующем запуске backend.")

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
    postprocessor_used: bool = False
    postprocessor_error: str | None = None


class LLMHealthResponse(BaseModel):
    ok: bool
    endpoint: str
    model: str
    error: str | None = None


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
    loaded_models: list[str] = []


class ErrorResponse(BaseModel):
    error: str
    detail: str


# === Endpoints ===

@app.get("/health")
async def health():
    """Health check."""
    return StatusResponse(
        status="ok",
        active_model="dual_asr_v2",
        model_loaded=models_manager.are_dual_asr_models_loaded(),
        loaded_models=[v.value for v in DUAL_ASR_VARIANTS if models_manager.get_loaded_model(v) is not None],
    )


@app.post("/transcribe", response_model=TranscriptionResponse)
async def transcribe_audio(
    file: UploadFile = File(...),
    llm_enabled: bool = Form(False),
    llm_endpoint: str = Form(DEFAULT_LLM_ENDPOINT),
    llm_model: str = Form(DEFAULT_LLM_MODEL),
    llm_api_key: str = Form(""),
    llm_prompt: str = Form(DEFAULT_LLM_PROMPT),
):
    """
    Принимает аудиофайл (WAV), возвращает распознанный текст.
    Поддерживает записи до 20 минут — длинные аудио дробятся автоматически.
    """
    if not models_manager.are_dual_asr_models_loaded():
        raise HTTPException(
            status_code=503,
            detail="Dual-ASR модели не загружены.",
        )

    # Сохраняем загруженный файл во временную директорию
    suffix = Path(file.filename).suffix if file.filename else ".wav"
    with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as tmp:
        shutil.copyfileobj(file.file, tmp)
        tmp_path = tmp.name

    try:
        settings = PostprocessorSettings(
            enabled=llm_enabled,
            endpoint=llm_endpoint.strip() or DEFAULT_LLM_ENDPOINT,
            model=llm_model.strip() or DEFAULT_LLM_MODEL,
            api_key=llm_api_key.strip() or os.environ.get("OPENAI_API_KEY", ""),
            prompt=llm_prompt.strip() or DEFAULT_LLM_PROMPT,
        )
        result = transcriber.transcribe_file(tmp_path, postprocessor_settings=settings)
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


@app.get("/llm/health", response_model=LLMHealthResponse)
async def llm_health(
    llm_endpoint: str = DEFAULT_LLM_ENDPOINT,
    llm_model: str = DEFAULT_LLM_MODEL,
    llm_api_key: str = "",
    llm_prompt: str = DEFAULT_LLM_PROMPT,
):
    settings = PostprocessorSettings(
        enabled=True,
        endpoint=llm_endpoint.strip() or DEFAULT_LLM_ENDPOINT,
        model=llm_model.strip() or DEFAULT_LLM_MODEL,
        api_key=llm_api_key.strip() or os.environ.get("OPENAI_API_KEY", ""),
        prompt=llm_prompt.strip() or DEFAULT_LLM_PROMPT,
        timeout_sec=30.0,
    )
    result = TranscriptPostprocessor(settings).health_check()
    return LLMHealthResponse(
        ok=result.used_llm,
        endpoint=settings.endpoint,
        model=settings.model,
        error=result.error,
    )


@app.post("/llm/health", response_model=LLMHealthResponse)
async def llm_health_post(
    llm_endpoint: str = Form(DEFAULT_LLM_ENDPOINT),
    llm_model: str = Form(DEFAULT_LLM_MODEL),
    llm_api_key: str = Form(""),
    llm_prompt: str = Form(DEFAULT_LLM_PROMPT),
):
    return await llm_health(
        llm_endpoint=llm_endpoint,
        llm_model=llm_model,
        llm_api_key=llm_api_key,
        llm_prompt=llm_prompt,
    )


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
