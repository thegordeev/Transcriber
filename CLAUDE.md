# Transcriber — карта проекта

Меню-бар приложение macOS для диктовки: ⌘+⌥+R записывает речь, распознаёт и кладёт
текст в буфер обмена. Текущая версия: **v2.2** (см. `docs/CHANGELOG.md`).

## Архитектура

Два процесса: Swift-приложение (UI, меню-бар, запись звука) запускает Python
FastAPI-бэкенд (распознавание) как subprocess на `127.0.0.1:19876`.

### Swift (`swift/Transcriber/Sources/`, SPM, без Xcode-проекта)

- `App/AppDelegate.swift` — жизненный цикл, запуск бэкенда, поллинг `/health`,
  флоу записи: `startRecording` / `finishRecording` (⌘+⌥+R повторно → распознать) /
  `cancelRecording` (кнопка ✕ в панели → выбросить аудио, никуда не отправлять).
- `App/AppState.swift` — ObservableObject со всеми настройками (UserDefaults +
  Keychain). Режим ASR: `whisper | gigaam | openai`. Ключ OpenAI хранится в
  Keychain под старым именем аккаунта `llmPostprocessorAPIKey` (не переименовывать —
  потеряется сохранённый ключ). Счётчики: `totalTranscriptionTokens`,
  `totalTranscriptionCostUSD`. История последних 10 транскрибаций:
  `history` (`TranscriptionHistoryEntry`, JSON в UserDefaults). Тарифы облака —
  `OpenAITranscribePricing` (при смене цен OpenAI править тут).
- `App/MenuBarManager.swift` — иконка, меню, статус («Готов» / «Загрузка модели… N%»).
- `Services/AudioRecorder.swift` — запись WAV 16kHz mono вручную (обход краша
  AVAudioFile на macOS 26). Микрофоны идентифицируются по стабильному UID
  (`kAudioDevicePropertyDeviceUID`), не по числовому AudioDeviceID.
- `Services/HotkeyManager.swift` — только ⌘+⌥+R через Carbon. Escape убран (v2.1).
- `Services/TranscriptionService.swift` — HTTP-клиент: `/health`, `/models/prepare`,
  `/transcribe`.
- `UI/RecordingPanelController.swift` — плавающий пилл (запись/обработка/готово/
  ошибка/отменено). Кнопка ✕ = отмена без распознавания.
- `UI/SettingsView.swift` — вкладки «Основные» (автозапуск, хоткей, микрофон,
  длительность), «Обработка» (ASR-режим с бейджами загрузки моделей, API key +
  токены/стоимость для облака, слова-паразиты) и «История» (последние 10
  транскрибаций с копированием).

### Python (`backend/`)

- `server.py` — FastAPI. Стартует мгновенно, модели НЕ грузит; Swift вызывает
  `POST /models/prepare` с режимом. `/health` отдаёт прогресс загрузки каждой модели.
- `models_manager.py` — загрузка/кэш моделей. Whisper MLX (`~/.cache/whisper_mlx`),
  GigaAM-v3 (кэш HuggingFace, грузится с `local_files_only=True` — интернет нужен
  только при первом скачивании). Прогресс оценивается по замерам из
  `~/.cache/transcriber_load_times.json`.
- `transcriber.py` — распознавание: whisper (mlx_whisper) / gigaam / openai
  (GPT-4o Transcribe, возвращает usage-токены). Обрезка тишины, сегментация длинных
  записей.
- `postprocessor.py` — только локальная очистка слов-паразитов (`TranscriptCleaner`).
  LLM-слияние удалено в v2.1.

## Сборка и тесты

```bash
bash scripts/setup_backend.sh      # один раз: venv в build/python_env
bash scripts/build_app.sh          # полная сборка build/Transcriber.app
cp -R build/Transcriber.app /Applications/

./build/python_env/bin/python3 -m unittest tests.test_v2_contract -v
```

`tests/test_v2_contract.py` — контрактные тесты бэкенда + проверки текстом
Swift-исходников (нет dual/LLM/Escape, есть UID микрофонов, токены и т.д.).

Быстрый smoke-тест бэкенда без записи голоса:
`say -v Milena -o test.wav --data-format=LEI16@16000 "текст"` → POST на `/transcribe`.

## Известные грабли

- Импорт torch/transformers при холодном старте ~35 с — это и есть «загрузка
  модели»; сам вес GigaAM грузится ~1-2 с. На это время `/health` может подлагивать
  (GIL) — Swift экстраполирует прогресс локально.
- Встроенный микрофон MacBook может писать тишину (см. README, Known Issues).
- Порт 19876 фиксированный: два экземпляра приложения одновременно не работают.
- `build/` (~2.9 GB) не в git; там python_env и собранный .app.
