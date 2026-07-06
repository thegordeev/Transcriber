"""
FastAPI-сервер для Transcriber.
Запускается как subprocess из Swift-приложения, слушает на localhost.

v2.1: сервер стартует мгновенно и не грузит модели сам — Swift-приложение
вызывает POST /models/prepare с выбранным режимом ASR, а прогресс загрузки
виден через GET /health.
"""

import os
import sys
import logging
import tempfile
import shutil
from pathlib import Path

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
from pydantic import BaseModel

from models_manager import ASR_MODE_VARIANTS, ModelsManager, ModelVariant, MODEL_REGISTRY
from postprocessor import CleanupSettings, TranscriptCleaner
from transcriber import Transcriber

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger(__name__)

models_manager = ModelsManager()
transcriber = Transcriber(models_manager)

DEFAULT_PORT = 19876

app = FastAPI(title="Transcriber Backend", version="2.1.0")


# === Pydantic модели ===

class TranscriptionResponse(BaseModel):
    text: str
    duration_ms: int
    audio_duration_sec: float
    asr_mode: str = "whisper"
    tokens_input: int | None = None
    tokens_output: int | None = None
    tokens_total: int | None = None
    tokens_input_audio: int | None = None
    tokens_input_text: int | None = None


class ModelLoadStatus(BaseModel):
    id: str
    name: str
    state: str  # not_loaded | downloading | loading | loaded | error
    progress: float
    message: str = ""
    estimated_sec: float | None = None


class StatusResponse(BaseModel):
    status: str
    model_loaded: bool
    preparing_mode: str | None = None
    models: list[ModelLoadStatus] = []


class ModelResponse(BaseModel):
    id: str
    name: str
    description: str
    has_builtin_punctuation: bool
    approximate_size_mb: int
    is_downloaded: bool
    is_loaded: bool
    is_active: bool


# === Endpoints ===

@app.get("/health")
async def health():
    status = models_manager.get_status()
    return StatusResponse(
        status="ok",
        model_loaded=status["mode_ready"],
        preparing_mode=status["preparing_mode"],
        models=[ModelLoadStatus(**m) for m in status["models"]],
    )


@app.post("/models/prepare")
async def prepare_models(asr_mode: str = Form(...)):
    """Запускает фоновую загрузку моделей для режима ASR. Возвращает статус сразу."""
    if asr_mode not in ASR_MODE_VARIANTS:
        raise HTTPException(status_code=400, detail=f"Неизвестный режим ASR: {asr_mode}")
    status = models_manager.prepare_for_mode(asr_mode)
    return StatusResponse(
        status="ok",
        model_loaded=status["mode_ready"],
        preparing_mode=status["preparing_mode"],
        models=[ModelLoadStatus(**m) for m in status["models"]],
    )


@app.post("/transcribe", response_model=TranscriptionResponse)
async def transcribe_audio(
    file: UploadFile = File(...),
    asr_mode: str = Form("whisper"),
    openai_api_key: str = Form(""),
    local_cleanup_enabled: bool = Form(False),
    local_filler_words: str = Form(""),
):
    """
    Принимает аудиофайл (WAV), возвращает распознанный текст.
    asr_mode: "whisper" | "gigaam" | "openai"
    """
    if asr_mode not in ASR_MODE_VARIANTS:
        raise HTTPException(status_code=400, detail=f"Неизвестный режим ASR: {asr_mode}")
    if not models_manager.is_mode_ready(asr_mode):
        raise HTTPException(status_code=503, detail="Модель ещё не загружена.")

    suffix = Path(file.filename).suffix if file.filename else ".wav"
    with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as tmp:
        shutil.copyfileobj(file.file, tmp)
        tmp_path = tmp.name

    try:
        filler_words_list = [w.strip() for w in local_filler_words.split(",") if w.strip()]
        cleanup = CleanupSettings(
            enabled=local_cleanup_enabled,
            filler_words=filler_words_list,
        )
        result = transcriber.transcribe_file(
            tmp_path,
            asr_mode=asr_mode,
            openai_api_key=openai_api_key.strip() or os.environ.get("OPENAI_API_KEY", ""),
            cleanup_settings=cleanup,
        )
        return TranscriptionResponse(**result)
    except Exception as e:
        logger.error(f"Ошибка транскрипции: {e}", exc_info=True)
        raise HTTPException(status_code=500, detail=str(e))
    finally:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass


@app.get("/models", response_model=list[ModelResponse])
async def list_models():
    return models_manager.list_models()


@app.post("/models/{model_id}/download")
async def download_model(model_id: str):
    try:
        variant = ModelVariant(model_id)
    except ValueError:
        raise HTTPException(status_code=404, detail=f"Модель '{model_id}' не найдена.")
    if MODEL_REGISTRY[variant].is_downloaded:
        return {"status": "already_downloaded", "model_id": model_id}
    success = models_manager.download_model(variant)
    if success:
        return {"status": "downloaded", "model_id": model_id}
    raise HTTPException(status_code=500, detail="Ошибка скачивания модели.")


@app.post("/models/{model_id}/activate")
async def activate_model(model_id: str):
    try:
        variant = ModelVariant(model_id)
    except ValueError:
        raise HTTPException(status_code=404, detail=f"Модель '{model_id}' не найдена.")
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
    try:
        variant = ModelVariant(model_id)
    except ValueError:
        raise HTTPException(status_code=404, detail=f"Модель '{model_id}' не найдена.")
    success = models_manager.delete_model(variant)
    if success:
        return {"status": "deleted", "model_id": model_id}
    raise HTTPException(status_code=500, detail="Ошибка удаления модели.")


def main():
    import uvicorn
    port = DEFAULT_PORT
    if len(sys.argv) > 1:
        try:
            port = int(sys.argv[1])
        except ValueError:
            pass
    logger.info(f"Запуск сервера на порту {port}")
    uvicorn.run(app, host="127.0.0.1", port=port, log_level="info", access_log=False)


if __name__ == "__main__":
    main()
