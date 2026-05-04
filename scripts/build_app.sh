#!/bin/bash
# ============================================================
# Скрипт полной сборки Transcriber.app
# Собирает Swift-приложение + встраивает Python-бэкенд
# ============================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
SWIFT_DIR="$PROJECT_DIR/swift"
BACKEND_DIR="$PROJECT_DIR/backend"
BUILD_DIR="$PROJECT_DIR/build"
APP_DIR="$BUILD_DIR/Transcriber.app"
ENV_DIR="$BUILD_DIR/python_env"

echo "🔨 Сборка Transcriber.app"
echo "========================="

# --- 1. Проверяем Python окружение ---
if [ ! -d "$ENV_DIR" ]; then
    echo "❌ Python-окружение не найдено. Сначала запустите:"
    echo "   ./scripts/setup_backend.sh"
    exit 1
fi

# --- 2. Собираем Swift-приложение ---
echo ""
echo "🍎 Сборка Swift-приложения..."

cd "$SWIFT_DIR"
swift build -c release --disable-sandbox 2>&1

# Создаём .app bundle
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

# Копируем бинарник
cp ".build/release/Transcriber" "$APP_DIR/Contents/MacOS/"

# Копируем Info.plist с раскрытием переменных
sed \
    -e 's|\$(PRODUCT_BUNDLE_IDENTIFIER)|com.gordeev.Transcriber|g' \
    -e 's|\$(EXECUTABLE_NAME)|Transcriber|g' \
    -e 's|\$(MACOSX_DEPLOYMENT_TARGET)|13.0|g' \
    "$SWIFT_DIR/Transcriber/Info.plist" > "$APP_DIR/Contents/Info.plist"

cd "$PROJECT_DIR"

# Копируем иконку приложения
ICON_SRC="$PROJECT_DIR/app-logo.icon"
if [ -d "$ICON_SRC" ]; then
    echo "  Копирую иконку приложения (.icon)..."
    cp -R "$ICON_SRC" "$APP_DIR/Contents/Resources/AppIcon.icon"
fi
ICNS_SRC="$BUILD_DIR/AppIcon.icns"
if [ -f "$ICNS_SRC" ]; then
    echo "  Копирую иконку приложения (.icns)..."
    cp "$ICNS_SRC" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

echo "  ✅ Swift-приложение собрано"

# --- 3. Встраиваем Python-бэкенд ---
echo ""
echo "🐍 Встраиваю Python-бэкенд в .app bundle..."

PYTHON_DEST="$APP_DIR/Contents/Resources/python_backend"
rm -rf "$PYTHON_DEST"
mkdir -p "$PYTHON_DEST"

# Копируем Python-окружение
echo "  Копирую Python-окружение..."
cp -R "$ENV_DIR/bin" "$PYTHON_DEST/"
cp -R "$ENV_DIR/lib" "$PYTHON_DEST/"

# Копируем файлы бэкенда
echo "  Копирую серверные файлы..."
cp "$BACKEND_DIR/server.py" "$PYTHON_DEST/"
cp "$BACKEND_DIR/transcriber.py" "$PYTHON_DEST/"
cp "$BACKEND_DIR/models_manager.py" "$PYTHON_DEST/"
cp "$BACKEND_DIR/postprocessor.py" "$PYTHON_DEST/"
cp "$BACKEND_DIR/requirements.txt" "$PYTHON_DEST/"

# Исправляем путь к Python (симлинк → реальный бинарник)
echo "  Исправляю пути..."
PYTHON_BIN="$PYTHON_DEST/bin/python3"
if [ -L "$PYTHON_BIN" ]; then
    REAL_PYTHON=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$PYTHON_BIN")
    rm "$PYTHON_BIN"
    cp "$REAL_PYTHON" "$PYTHON_BIN"
fi

echo "  ✅ Python-бэкенд встроен"

# --- 4. Ad-hoc подпись (чтобы разрешения помнились между пересборками) ---
echo ""
echo "✍️  Подписываю приложение (ad-hoc)..."
# Подписываем сначала python-бинарники внутри бандла
find "$APP_DIR/Contents/Resources/python_backend/bin" -type f -exec \
    codesign --force --sign - --timestamp=none {} \; 2>/dev/null || true
# Подписываем само приложение
codesign --force --deep --sign - --timestamp=none "$APP_DIR" 2>/dev/null || true
echo "  ✅ Подписано"

# --- 5. Снимаем карантин (для запуска без Gatekeeper) ---
echo ""
echo "🔓 Снимаю карантин..."
xattr -dr com.apple.quarantine "$APP_DIR" 2>/dev/null || true

# --- 5. Финализация ---
echo ""
echo "📦 Финализация..."
APP_SIZE=$(du -sh "$APP_DIR" | cut -f1)
echo "  Размер приложения: $APP_SIZE"

echo ""
echo "✅ Сборка завершена!"
echo "  Приложение: $APP_DIR"
echo ""
echo "Запустить:"
echo "  open \"$APP_DIR\""
echo ""
echo "Установить в /Applications:"
echo "  cp -R \"$APP_DIR\" /Applications/"
