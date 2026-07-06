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

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger(__name__)

models_manager = ModelsManager()
transcriber = Transcriber(models_manager)

DEFAULT_PORT = 19876


@asynccontextmanager
async def lifespan(app: FastAPI):
    logger.info("Transcriber backend запускается...")
    try:
        models_manager.load_dual_asr_models()
        logger.info("Dual-ASR модели готовы: %s", [v.value for v in DUAL_ASR_VARIANTS])
    except Exception as e:
        logger.warning(f"Не удалось загрузить dual-ASR модели при старте: {e}")
    yield
    logger.info("Завершение работы backend...")
    models_manager.unload_model()


app = FastAPI(title="Transcriber Backend", version="1.1.0", lifespan=lifespan)


# === Pydantic модели ===

class TranscriptionResponse(BaseModel):
    text: str
    duration_ms: int
    audio_duration_sec: float
    postprocessor_used: bool = False
    postprocessor_error: str | None = None
    asr_mode: str = "dual"


class LLMHealthResponse(BaseModel):
    ok: bool
    endpoint: str
    model: str
    error: str | None = None


class LLMProcessResponse(BaseModel):
    text: str
    used_llm: bool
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
    llm_prompt: str = Form(""),
    llm_max_output_tokens: int = Form(1024),
    local_cleanup_enabled: bool = Form(False),
    local_filler_words: str = Form(""),
    asr_mode: str = Form("dual"),
):
    """
    Принимает аудиофайл (WAV), возвращает распознанный текст.
    asr_mode: "dual" | "whisper" | "gigaam" | "openai"
    """
    if asr_mode != "openai" and not models_manager.are_dual_asr_models_loaded():
        raise HTTPException(status_code=503, detail="Dual-ASR модели не загружены.")

    suffix = Path(file.filename).suffix if file.filename else ".wav"
    with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as tmp:
        shutil.copyfileobj(file.file, tmp)
        tmp_path = tmp.name

    try:
        filler_words_list = [w.strip() for w in local_filler_words.split(",") if w.strip()]

        settings = PostprocessorSettings(
            enabled=llm_enabled,
            endpoint=llm_endpoint.strip() or DEFAULT_LLM_ENDPOINT,
            model=llm_model.strip() or DEFAULT_LLM_MODEL,
            api_key=llm_api_key.strip() or os.environ.get("OPENAI_API_KEY", ""),
            prompt=llm_prompt,  # передаём как есть, postprocessor разберётся с дефолтом
            max_output_tokens=llm_max_output_tokens,
            local_cleanup_enabled=local_cleanup_enabled,
            filler_words=filler_words_list,
        )

        result = transcriber.transcribe_file(
            tmp_path,
            postprocessor_settings=settings,
            asr_mode=asr_mode,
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


@app.get("/llm/health", response_model=LLMHealthResponse)
async def llm_health(
    llm_endpoint: str = DEFAULT_LLM_ENDPOINT,
    llm_model: str = DEFAULT_LLM_MODEL,
    llm_api_key: str = "",
    llm_prompt: str = "",
    llm_max_output_tokens: int = 256,
):
    settings = PostprocessorSettings(
        enabled=True,
        endpoint=llm_endpoint.strip() or DEFAULT_LLM_ENDPOINT,
        model=llm_model.strip() or DEFAULT_LLM_MODEL,
        api_key=llm_api_key.strip() or os.environ.get("OPENAI_API_KEY", ""),
        prompt=llm_prompt,
        timeout_sec=30.0,
        max_output_tokens=llm_max_output_tokens,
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
    llm_prompt: str = Form(""),
    llm_max_output_tokens: int = Form(256),
):
    return await llm_health(
        llm_endpoint=llm_endpoint,
        llm_model=llm_model,
        llm_api_key=llm_api_key,
        llm_prompt=llm_prompt,
        llm_max_output_tokens=llm_max_output_tokens,
    )


@app.post("/llm/process", response_model=LLMProcessResponse)
async def llm_process(
    gigaam_text: str = Form(""),
    whisper_text: str = Form(""),
    llm_enabled: bool = Form(True),
    llm_endpoint: str = Form(DEFAULT_LLM_ENDPOINT),
    llm_model: str = Form(DEFAULT_LLM_MODEL),
    llm_api_key: str = Form(""),
    llm_prompt: str = Form(""),
    llm_max_output_tokens: int = Form(1024),
    local_cleanup_enabled: bool = Form(False),
    local_filler_words: str = Form(""),
):
    """Тестирует промпт на произвольном тексте без записи аудио."""
    filler_words_list = [w.strip() for w in local_filler_words.split(",") if w.strip()]
    settings = PostprocessorSettings(
        enabled=llm_enabled,
        endpoint=llm_endpoint.strip() or DEFAULT_LLM_ENDPOINT,
        model=llm_model.strip() or DEFAULT_LLM_MODEL,
        api_key=llm_api_key.strip() or os.environ.get("OPENAI_API_KEY", ""),
        prompt=llm_prompt,
        max_output_tokens=llm_max_output_tokens,
        local_cleanup_enabled=local_cleanup_enabled,
        filler_words=filler_words_list,
    )
    result = TranscriptPostprocessor(settings).process_text(gigaam_text, whisper_text)
    return LLMProcessResponse(text=result.text, used_llm=result.used_llm, error=result.error)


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
