#!/bin/bash
# ============================================================
# Скрипт настройки Python-бэкенда для Transcriber
# Создаёт изолированное окружение с conda-pack для встраивания в .app
# ============================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
BACKEND_DIR="$PROJECT_DIR/backend"
ENV_DIR="$PROJECT_DIR/build/python_env"

echo "🐍 Настройка Python-бэкенда для Transcriber"
echo "============================================"

# --- 1. Проверяем зависимости ---
echo ""
echo "📋 Проверяю зависимости..."

if ! command -v python3 &> /dev/null; then
    echo "❌ Python3 не найден. Установите Python 3.10+."
    exit 1
fi

PYTHON_VERSION=$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')
echo "  Python: $PYTHON_VERSION"

if ! command -v ffmpeg &> /dev/null; then
    echo "⚠️  FFmpeg не найден. Устанавливаю через Homebrew..."
    if command -v brew &> /dev/null; then
        brew install ffmpeg
    else
        echo "❌ Homebrew не найден. Установите FFmpeg вручную: https://ffmpeg.org/"
        exit 1
    fi
fi
echo "  FFmpeg: ✅"

# --- 2. Создаём виртуальное окружение ---
echo ""
echo "📦 Создаю виртуальное окружение в $ENV_DIR..."

rm -rf "$ENV_DIR"
python3 -m venv "$ENV_DIR"
source "$ENV_DIR/bin/activate"

# --- 3. Устанавливаем зависимости ---
echo ""
echo "📥 Устанавливаю зависимости (это может занять несколько минут)..."

pip install --upgrade pip
pip install -r "$BACKEND_DIR/requirements.txt"

# --- 4. Проверяем импорты ---
echo ""
echo "🔍 Проверяю импорты..."

python3 -c "
import torch
import torchaudio
import transformers
import fastapi
import uvicorn
print(f'  PyTorch: {torch.__version__}')
print(f'  torchaudio: {torchaudio.__version__}')
print(f'  transformers: {transformers.__version__}')
print(f'  FastAPI: {fastapi.__version__}')

# Проверяем поддержку Apple Silicon MPS
if torch.backends.mps.is_available():
    print('  Apple MPS: ✅ (GPU ускорение доступно)')
else:
    print('  Apple MPS: ❌ (будет использоваться CPU)')
"

# --- 5. Предзагрузка модели (опционально) ---
echo ""
read -p "🧠 Скачать модель GigaAM v3 E2E RNNT сейчас? (~450 МБ) [y/N] " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    echo "Скачиваю модель..."
    python3 -c "
from transformers import AutoModel
model = AutoModel.from_pretrained(
    'ai-sage/GigaAM-v3',
    revision='e2e_rnnt',
    trust_remote_code=True,
)
print('✅ Модель скачана и кэширована.')
"
fi

echo ""
echo "✅ Python-бэкенд готов!"
echo ""
echo "Для тестирования запустите:"
echo "  source $ENV_DIR/bin/activate"
echo "  cd $BACKEND_DIR"
echo "  python server.py"
echo ""
echo "Бэкенд будет доступен на http://127.0.0.1:19876"
