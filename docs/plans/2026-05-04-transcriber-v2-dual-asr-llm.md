# Transcriber V2 Dual ASR LLM Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build Transcriber v2 that always runs Whisper large-v3 and GigaAM v3 E2E RNNT, then uses an editable LLM prompt to merge and correct both transcripts before copying text.

**Architecture:** Backend will expose a fixed dual-ASR transcription path and an optional OpenAI-compatible LLM postprocessor. Swift settings will stop offering ASR model selection and instead expose LLM postprocessing controls: enabled flag, endpoint URL, model name, and editable prompt. The app version will be marked as v2 in bundle metadata.

**Tech Stack:** SwiftUI/AppKit frontend, FastAPI backend, MLX Whisper, GigaAM via Transformers, OpenAI-compatible local LLM HTTP API such as Ollama/LM Studio.

---

### Task 1: Persist v2 LLM settings in Swift

**Files:**
- Modify: `swift/Transcriber/Sources/App/AppState.swift`
- Modify: `swift/Transcriber/Sources/Services/TranscriptionService.swift`

- [ ] Add settings for postprocessor enabled, endpoint, model name, prompt.
- [ ] Send those settings with `/transcribe` multipart request.
- [ ] Keep defaults local and editable: endpoint `http://127.0.0.1:11434/v1/chat/completions`, model `qwen3:14b`, prompt with rules for merging GigaAM and Whisper.

### Task 2: Replace model settings UI with v2 postprocessor UI

**Files:**
- Modify: `swift/Transcriber/Sources/UI/SettingsView.swift`
- Modify: `swift/Transcriber/Sources/App/MenuBarManager.swift`
- Modify: `swift/Transcriber/Sources/App/AppDelegate.swift`

- [ ] Remove model picker/menu selection from user-facing UI.
- [ ] Show fixed ASR stack: Whisper large-v3 + GigaAM v3 E2E RNNT.
- [ ] Add controls to enable/disable LLM postprocessor and edit endpoint/model/prompt.
- [ ] Remove runtime model activation from menu/settings flow.

### Task 3: Add backend dual ASR and LLM postprocessor

**Files:**
- Modify: `backend/models_manager.py`
- Modify: `backend/transcriber.py`
- Modify: `backend/server.py`

- [ ] Let backend load and keep both fixed models.
- [ ] Run GigaAM and Whisper on the same trimmed audio.
- [ ] Add optional postprocessing request to OpenAI-compatible chat completions endpoint.
- [ ] If LLM fails or is disabled, fall back to a deterministic combined transcript, preferring GigaAM.

### Task 4: Mark app as version 2 and build/install

**Files:**
- Modify: `swift/Transcriber/Info.plist`
- Modify: `swift/Transcriber/Sources/Info.plist` if needed

- [ ] Set app visible version to `2.0.0` and build number `2`.
- [ ] Run Python compile checks and Swift release build.
- [ ] Run full app build script.
- [ ] Replace `/Applications/Transcriber.app` and verify backend health.

### Task 5: Manual quality check

**Checks:**
- [ ] Verify `/health` reports backend ready.
- [ ] Verify `/models` or equivalent status includes both fixed models.
- [ ] Verify transcription works with LLM disabled.
- [ ] Verify LLM request payload is formed correctly when enabled; if no local LLM is running, UI/backend must fail soft and still return text.
