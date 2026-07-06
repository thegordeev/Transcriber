import SwiftUI
import AVFoundation

/// Окно настроек: вкладки «Основные» и «Обработка»
struct SettingsView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        TabView {
            GeneralSettingsTab()
                .environmentObject(appState)
                .tabItem { Label("Основные", systemImage: "gear") }

            ProcessingSettingsTab()
                .environmentObject(appState)
                .tabItem { Label("Обработка", systemImage: "waveform") }
        }
        .frame(width: 580, height: 620)
        .onDisappear {
            appState.saveAllSettings()
        }
    }
}

// MARK: - Вкладка «Основные»

struct GeneralSettingsTab: View {
    @EnvironmentObject var appState: AppState
    @State private var inputDevices: [(id: String, name: String)] = [
        (id: "default", name: "Системный (по умолчанию)")
    ]
    @State private var isRecordingHotkey = false

    var body: some View {
        Form {
            Toggle("Запускать вместе с системой", isOn: $appState.launchAtLogin)
                .onChange(of: appState.launchAtLogin) { _ in
                    NotificationCenter.default.post(name: .launchAtLoginChanged, object: nil)
                }

            Divider()

            HStack {
                Text("Горячая клавиша:")
                Spacer()
                HotkeyRecorderView(isRecording: $isRecordingHotkey, currentHotkey: "⌘+⌥+R")
            }

            Divider()

            // Микрофон
            Picker("Микрофон:", selection: Binding(
                get: { appState.selectedInputDeviceID ?? "default" },
                set: { appState.selectedInputDeviceID = ($0 == "default") ? nil : $0 }
            )) {
                ForEach(inputDevices, id: \.id) { device in
                    Text(device.name).tag(device.id)
                }
            }
            .onAppear { refreshDevices() }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Макс. длительность записи:")
                    Spacer()
                    Text(formatDuration(appState.maxRecordingDuration))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $appState.maxRecordingDuration, in: 30...1200, step: 30)
            }

            Divider()

            Toggle("Звуковые уведомления", isOn: $appState.soundNotifications)
        }
        .padding(20)
    }

    private func refreshDevices() {
        let found = AudioRecorder.availableInputDevices()
        inputDevices = found.isEmpty
            ? [(id: "default", name: "Системный (по умолчанию)")]
            : found
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return secs == 0 ? "\(mins) мин" : "\(mins) мин \(secs) сек"
    }
}

// MARK: - Виджет горячей клавиши

struct HotkeyRecorderView: View {
    @Binding var isRecording: Bool
    var currentHotkey: String

    var body: some View {
        Button(action: { isRecording.toggle() }) {
            Text(isRecording ? "Нажмите комбинацию..." : currentHotkey)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isRecording ? Color.accentColor : Color.gray.opacity(0.5), lineWidth: 1)
                        .background(RoundedRectangle(cornerRadius: 6)
                            .fill(isRecording ? Color.accentColor.opacity(0.1) : Color.clear))
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Вкладка «Обработка»

struct ProcessingSettingsTab: View {
    @EnvironmentObject var appState: AppState
    @State private var transcriptionService: TranscriptionService?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ASRSection()
                    .environmentObject(appState)

                Divider().padding(.vertical, 12)

                LocalCleanupSection()
                    .environmentObject(appState)

                Divider().padding(.vertical, 12)

                LLMSection(transcriptionService: $transcriptionService)
                    .environmentObject(appState)
            }
            .padding(20)
        }
        .onAppear {
            transcriptionService = TranscriptionService(appState: appState)
        }
    }
}

// MARK: - ASR режим

struct ASRSection: View {
    @EnvironmentObject var appState: AppState

    let modes: [(value: String, label: String, hint: String)] = [
        ("dual",    "Whisper + GigaAM", "Лучшее качество: русский из GigaAM, английские слова из Whisper"),
        ("whisper", "Только Whisper",   "Быстрее, хорошо справляется с обоими языками"),
        ("gigaam",  "Только GigaAM",    "Максимальное качество русского, без английского"),
        ("openai",  "GPT-4o Transcribe", "Облачное распознавание OpenAI, нужен API key"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Распознавание (ASR)")
                .font(.headline)

            ForEach(modes, id: \.value) { mode in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: appState.selectedASRMode == mode.value
                          ? "largecircle.fill.circle" : "circle")
                        .foregroundColor(appState.selectedASRMode == mode.value ? .accentColor : .secondary)
                        .onTapGesture { appState.selectedASRMode = mode.value }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(mode.label).font(.body)
                        Text(mode.hint).font(.caption).foregroundColor(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { appState.selectedASRMode = mode.value }
            }
        }
    }
}

// MARK: - Локальная очистка

struct LocalCleanupSection: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Удалять слова-паразиты", isOn: $appState.localCleanupEnabled)
                .font(.headline)

            if appState.localCleanupEnabled {
                Text("Слова/фразы через запятую, которые будут вырезаны из результата:")
                    .font(.caption)
                    .foregroundColor(.secondary)

                TextEditor(text: $appState.localFillerWords)
                    .font(.system(size: 12))
                    .frame(minHeight: 80, maxHeight: 120)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.25), lineWidth: 1))

                HStack {
                    Button("Сбросить список") {
                        appState.localFillerWords = AppState.defaultFillerWords
                    }
                    .font(.caption)
                    Spacer()
                }
            }
        }
    }
}

// MARK: - LLM секция

private let llmModelPresets: [(label: String, model: String, endpoint: String)] = [
    ("GPT-5.4 nano",     "gpt-5.4-nano",          "https://api.openai.com/v1/responses"),
    ("GPT-4o mini",      "gpt-4o-mini",           "https://api.openai.com/v1/chat/completions"),
    ("GPT-4o",           "gpt-4o",                "https://api.openai.com/v1/chat/completions"),
    ("GPT-4.1 mini",     "gpt-4.1-mini",          "https://api.openai.com/v1/chat/completions"),
    ("GPT-4.1 nano",     "gpt-4.1-nano",          "https://api.openai.com/v1/chat/completions"),
    ("GPT-4o Audio ✦",   "gpt-4o-audio-preview",  "https://api.openai.com/v1/chat/completions"),
    ("Своя модель…",     "",                       ""),
]

struct LLMSection: View {
    @EnvironmentObject var appState: AppState
    @Binding var transcriptionService: TranscriptionService?

    @State private var selectedPresetLabel: String = "Своя модель…"
    @State private var testInput: String = ""
    @State private var testOutput: String = ""
    @State private var isTesting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Улучшать результат через LLM", isOn: $appState.llmPostprocessorEnabled)
                .font(.headline)

            if appState.llmPostprocessorEnabled {
                // Статус
                HStack(spacing: 6) {
                    Text("Статус:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(appState.llmPostprocessorStatus)
                        .font(.caption)
                    Spacer()
                    Button("Проверить") { checkLLM() }
                        .font(.caption)
                }

                Divider()

                // Модель
                VStack(alignment: .leading, spacing: 4) {
                    Text("Модель").font(.caption).foregroundColor(.secondary)
                    Picker("", selection: $selectedPresetLabel) {
                        ForEach(llmModelPresets, id: \.label) { p in
                            Text(p.label).tag(p.label)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: selectedPresetLabel) { label in
                        if let preset = llmModelPresets.first(where: { $0.label == label }), !preset.model.isEmpty {
                            appState.llmPostprocessorModel = preset.model
                            appState.llmPostprocessorEndpoint = preset.endpoint
                        }
                    }

                    // Если своя модель — показываем поля
                    if selectedPresetLabel == "Своя модель…" {
                        TextField("Endpoint (https://...)", text: $appState.llmPostprocessorEndpoint)
                            .textFieldStyle(.roundedBorder)
                        TextField("Модель (gpt-5.4-nano)", text: $appState.llmPostprocessorModel)
                            .textFieldStyle(.roundedBorder)
                    }

                    if selectedPresetLabel == "GPT-4o Audio ✦" {
                        Text("Эта модель оптимизирована для аудиоконтента и лучше понимает разговорную речь.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                // API Key
                VStack(alignment: .leading, spacing: 4) {
                    Text("OpenAI API Key").font(.caption).foregroundColor(.secondary)
                    SecureField("sk-...", text: $appState.llmPostprocessorAPIKey)
                        .textFieldStyle(.roundedBorder)
                    Text("Хранится в Keychain.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                // Max tokens
                HStack {
                    Text("Макс. токенов ответа:").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Stepper(
                        "\(appState.llmMaxOutputTokens)",
                        value: $appState.llmMaxOutputTokens,
                        in: 128...4096,
                        step: 128
                    )
                }

                Divider()

                // Промпт
                VStack(alignment: .leading, spacing: 4) {
                    Text("Промпт").font(.caption).foregroundColor(.secondary)
                    TextEditor(text: $appState.llmPostprocessorPrompt)
                        .font(.system(size: 12))
                        .frame(minHeight: 120)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.25), lineWidth: 1))
                }

                HStack {
                    Button("Сбросить промпт") {
                        appState.llmPostprocessorPrompt = AppState.defaultLLMPrompt
                    }
                    .font(.caption)
                    Spacer()
                    Text("При ошибке LLM текст вернётся без улучшения.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Divider()

                // Тест промпта
                VStack(alignment: .leading, spacing: 6) {
                    Text("Тест промпта")
                        .font(.subheadline)
                        .fontWeight(.medium)

                    Text("Введи текст (будет подан как GigaAM-транскрипция) и нажми «Тест»:")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    TextEditor(text: $testInput)
                        .font(.system(size: 12))
                        .frame(minHeight: 70)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.25), lineWidth: 1))

                    HStack {
                        Button(action: runTest) {
                            if isTesting {
                                ProgressView().scaleEffect(0.7)
                            } else {
                                Text("Тест")
                            }
                        }
                        .disabled(testInput.trimmingCharacters(in: .whitespaces).isEmpty || isTesting)

                        if !appState.lastTranscription.isEmpty {
                            Button("Вставить последнюю транскрипцию") {
                                testInput = appState.lastTranscription
                            }
                            .font(.caption)
                        }
                        Spacer()
                    }

                    if !testOutput.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Результат:").font(.caption).foregroundColor(.secondary)
                            Text(testOutput)
                                .font(.system(size: 12))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.gray.opacity(0.08))
                                .cornerRadius(6)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .onAppear {
            syncPresetFromState()
            checkLLM()
        }
        .onChange(of: appState.llmPostprocessorEnabled) { _ in checkLLM() }
        .onChange(of: appState.llmPostprocessorModel) { _ in syncPresetFromState() }
    }

    // MARK: - Helpers

    private func syncPresetFromState() {
        if let match = llmModelPresets.first(where: {
            $0.model == appState.llmPostprocessorModel && !$0.model.isEmpty
        }) {
            selectedPresetLabel = match.label
        } else {
            selectedPresetLabel = "Своя модель…"
        }
    }

    private func checkLLM() {
        guard appState.llmPostprocessorEnabled else {
            appState.llmPostprocessorStatus = "Выключена"
            return
        }
        appState.llmPostprocessorStatus = "Проверка..."
        TranscriptionService(appState: appState).llmHealthCheck { health in
            DispatchQueue.main.async {
                guard let health else {
                    appState.llmPostprocessorStatus = "Недоступна"
                    return
                }
                appState.llmPostprocessorStatus = health.ok
                    ? "✓ \(health.model)"
                    : "✗ Недоступна: \(health.error ?? "unknown")"
            }
        }
    }

    private func runTest() {
        guard let svc = transcriptionService else { return }
        isTesting = true
        testOutput = ""
        // Подаём введённый текст как GigaAM, тот же — как Whisper
        svc.llmProcess(gigaamText: testInput, whisperText: testInput) { result in
            DispatchQueue.main.async {
                isTesting = false
                if let r = result {
                    testOutput = r.text.isEmpty ? "(пустой ответ)" : r.text
                    if let err = r.error {
                        testOutput = "Ошибка: \(err)"
                    }
                } else {
                    testOutput = "Ошибка: не удалось подключиться к бэкенду."
                }
            }
        }
    }
}
