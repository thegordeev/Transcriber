# Transcriber — Инструкция по сборке

## Требования

- **macOS 13.0** (Ventura) или новее
- **Xcode 15+** (для сборки Swift-приложения)
- **Python 3.10+**
- **FFmpeg** (для обработки аудио)
- **Homebrew** (для установки зависимостей)
- ~2 ГБ свободного места (Python-окружение + модель)

## Быстрый старт

```bash
# 1. Настройка Python-бэкенда
./scripts/setup_backend.sh

# 2. Сборка приложения
./scripts/build_app.sh

# 3. Запуск
open build/Transcriber.app
```

## Пошаговая сборка

### Шаг 1: Установка системных зависимостей

```bash
# Xcode Command Line Tools
xcode-select --install

# FFmpeg
brew install ffmpeg
```

### Шаг 2: Python-бэкенд

```bash
# Запускает скрипт, который:
# - создаёт виртуальное окружение
# - устанавливает PyTorch, transformers, FastAPI
# - опционально скачивает модель GigaAM
./scripts/setup_backend.sh
```

**Тестирование бэкенда отдельно:**

```bash
source build/python_env/bin/activate
cd backend
python server.py
# Сервер запустится на http://127.0.0.1:19876
# Проверка: curl http://127.0.0.1:19876/health
```

### Шаг 3: Сборка Swift-приложения

**Вариант A: Через Xcode (рекомендуется)**

1. Откройте `swift/Transcriber.xcodeproj` в Xcode
2. Выберите scheme `Transcriber` и target `My Mac`
3. Настройте Signing & Capabilities (ваш Apple Developer аккаунт)
4. Build & Run (⌘+R)

**Вариант B: Через Swift Package Manager**

```bash
cd swift
swift build -c release
```

**Вариант C: Полная автоматическая сборка**

```bash
./scripts/build_app.sh
```

### Шаг 4: Первый запуск

1. Запустите `Transcriber.app`
2. macOS попросит разрешения:
   - **Микрофон** — для записи голоса
   - **Accessibility** — для вставки текста в другие приложения
   - **Input Monitoring** — для глобальных горячих клавиш
3. При первом использовании скачается модель GigaAM (~450 МБ)
4. Нажмите `⌘+R+E` для начала записи

## Структура проекта

```
Transcriber/
├── PRD_Transcriber.md          # Документация продукта
├── BUILD_GUIDE.md              # Эта инструкция
├── backend/                    # Python-бэкенд
│   ├── server.py               # FastAPI-сервер (порт 19876)
│   ├── transcriber.py          # Ядро распознавания речи
│   ├── models_manager.py       # Управление моделями GigaAM
│   └── requirements.txt        # Python-зависимости
├── swift/                      # macOS-приложение
│   ├── Package.swift           # Swift Package Manager конфиг
│   └── Transcriber/
│       ├── Info.plist           # Конфигурация приложения
│       ├── Transcriber.entitlements
│       └── Sources/
│           ├── App/
│           │   ├── TranscriberApp.swift    # Точка входа
│           │   ├── AppDelegate.swift       # Жизненный цикл + оркестрация
│           │   ├── AppState.swift          # Центральное состояние
│           │   └── MenuBarManager.swift    # Иконка «T» в menu bar
│           ├── Services/
│           │   ├── AudioRecorder.swift     # Запись с микрофона (16kHz WAV)
│           │   ├── HotkeyManager.swift     # Глобальный хоткей ⌘+R+E
│           │   ├── TranscriptionService.swift  # HTTP-клиент к бэкенду
│           │   └── TextInserter.swift      # Вставка текста через ⌘+V
│           └── UI/
│               ├── RecordingPanelController.swift  # Плавающая панель
│               └── SettingsView.swift      # Окно настроек
└── scripts/
    ├── setup_backend.sh        # Настройка Python-окружения
    └── build_app.sh            # Полная сборка .app
```

## Создание Xcode проекта (если нужен .xcodeproj)

Swift Package Manager работает из коробки, но для полноценной сборки с ресурсами рекомендуется Xcode:

1. Откройте Xcode → File → New → Project
2. Выберите macOS → App
3. Настройки:
   - Product Name: `Transcriber`
   - Bundle Identifier: `com.transcriber.app`
   - Interface: SwiftUI
   - Language: Swift
   - Deployment Target: macOS 13.0
4. Удалите сгенерированные файлы и добавьте файлы из `swift/Transcriber/Sources/`
5. Добавьте `Info.plist` и `Transcriber.entitlements` в настройках проекта
6. В Build Settings:
   - Установите `INFOPLIST_FILE` = `Transcriber/Info.plist`
   - Добавьте Build Phase «Run Script» для копирования Python-бэкенда:
     ```bash
     cp -R "${PROJECT_DIR}/../build/python_env" "${BUILT_PRODUCTS_DIR}/${PRODUCT_NAME}.app/Contents/Resources/python_backend"
     cp "${PROJECT_DIR}/../backend/"*.py "${BUILT_PRODUCTS_DIR}/${PRODUCT_NAME}.app/Contents/Resources/python_backend/"
     ```

## Устранение проблем

**«Accessibility доступ не предоставлен»**
→ System Settings → Privacy & Security → Accessibility → добавьте Transcriber

**«Микрофон не доступен»**
→ System Settings → Privacy & Security → Microphone → включите для Transcriber

**Backend не запускается**
→ Проверьте что Python-окружение создано: `ls build/python_env/bin/python3`
→ Проверьте порт: `lsof -i :19876`

**Модель не скачивается**
→ Проверьте интернет-соединение
→ Ручное скачивание: `python -c "from transformers import AutoModel; AutoModel.from_pretrained('ai-sage/GigaAM-v3', revision='e2e_rnnt', trust_remote_code=True)"`
→ Модели кэшируются в `~/.cache/huggingface/hub/`
