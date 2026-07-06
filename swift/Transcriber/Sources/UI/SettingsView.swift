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

            HistoryTab()
                .environmentObject(appState)
                .tabItem { Label("История", systemImage: "clock.arrow.circlepath") }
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
            HStack {
                Picker("Микрофон:", selection: Binding(
                    get: { appState.selectedInputDeviceID ?? "default" },
                    set: { appState.selectedInputDeviceID = ($0 == "default") ? nil : $0 }
                )) {
                    ForEach(inputDevices, id: \.id) { device in
                        Text(device.name).tag(device.id)
                    }
                }

                Button(action: refreshDevices) {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Обновить список микрофонов")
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

        // Если сохранённое устройство исчезло (или осталось от старого формата
        // с нестабильными числовыми ID) — откатываемся на системный по умолчанию,
        // иначе пикер отображается пустым.
        if let selected = appState.selectedInputDeviceID,
           !inputDevices.contains(where: { $0.id == selected }) {
            appState.selectedInputDeviceID = nil
        }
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ASRSection()
                    .environmentObject(appState)

                Divider().padding(.vertical, 12)

                LocalCleanupSection()
                    .environmentObject(appState)
            }
            .padding(20)
        }
    }
}

// MARK: - ASR режим

struct ASRSection: View {
    @EnvironmentObject var appState: AppState

    let modes: [(value: String, label: String, hint: String, modelID: String?)] = [
        ("whisper", "Whisper",           "Локально, хорошо справляется с русским и английским", "whisper_large_v3"),
        ("gigaam",  "GigaAM",            "Локально, максимальное качество русского, без английского", "v3_e2e_rnnt"),
        ("openai",  "GPT-4o Transcribe", "Облачное распознавание OpenAI, нужен API key", nil),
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

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 8) {
                            Text(mode.label).font(.body)
                            if let modelID = mode.modelID {
                                ModelStatusBadge(modelID: modelID)
                                    .environmentObject(appState)
                            }
                        }
                        Text(mode.hint).font(.caption).foregroundColor(.secondary)

                        // Прогресс-бар загрузки модели
                        if let modelID = mode.modelID,
                           let status = appState.modelStatuses.first(where: { $0.id == modelID }),
                           status.state == "loading" || status.state == "downloading" {
                            VStack(alignment: .leading, spacing: 2) {
                                ProgressView(value: status.progress)
                                    .frame(maxWidth: 260)
                                Text(status.state == "downloading"
                                     ? "Скачивание из интернета (только первый раз)…"
                                     : "Загрузка в память…")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { appState.selectedASRMode = mode.value }
            }

            if appState.selectedASRMode == "openai" {
                OpenAISection()
                    .environmentObject(appState)
                    .padding(.top, 8)
            }
        }
    }
}

// MARK: - Бейдж статуса модели

struct ModelStatusBadge: View {
    @EnvironmentObject var appState: AppState
    let modelID: String

    var body: some View {
        let status = appState.modelStatuses.first(where: { $0.id == modelID })
        let state = status?.state ?? "not_loaded"

        switch state {
        case "loaded":
            badge(text: "Загружена", color: .green)
        case "loading", "downloading":
            badge(text: "Загружается \(Int((status?.progress ?? 0) * 100))%", color: .orange)
        case "error":
            badge(text: "Ошибка", color: .red)
        default:
            badge(text: "Не загружена", color: .gray)
        }
    }

    private func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundColor(color)
            .clipShape(Capsule())
    }
}

// MARK: - OpenAI (облачное распознавание)

struct OpenAISection: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("OpenAI API Key").font(.caption).foregroundColor(.secondary)
                SecureField("sk-...", text: $appState.openAIAPIKey)
                    .textFieldStyle(.roundedBorder)
                Text("Хранится в Keychain.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            // Счётчик токенов и денег
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Потрачено").font(.caption).foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        if let last = appState.lastTranscriptionTokens {
                            let lastCost = appState.lastTranscriptionCostUSD.map { " (\(OpenAITranscribePricing.format($0)))" } ?? ""
                            Text("Последняя: \(last) ток.\(lastCost)")
                                .font(.caption)
                        }
                        Text("Всего: \(appState.totalTranscriptionTokens) ток. (\(OpenAITranscribePricing.format(appState.totalTranscriptionCostUSD)))")
                            .font(.caption)
                    }
                    Text("Тариф gpt-4o-transcribe: аудио-вход $\(String(format: "%.2f", OpenAITranscribePricing.audioInputPer1M)), выход $\(String(format: "%.2f", OpenAITranscribePricing.outputPer1M)) за 1 млн токенов")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Сбросить счётчик") {
                    appState.totalTranscriptionTokens = 0
                    appState.totalTranscriptionCostUSD = 0
                    appState.lastTranscriptionTokens = nil
                    appState.lastTranscriptionCostUSD = nil
                }
                .font(.caption)
            }
            .padding(8)
            .background(Color.gray.opacity(0.08))
            .cornerRadius(6)
        }
        .padding(.leading, 24)
    }
}

// MARK: - Вкладка «История»

struct HistoryTab: View {
    @EnvironmentObject var appState: AppState
    @State private var copiedEntryID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Последние \(AppState.maxHistoryEntries) транскрибаций")
                    .font(.headline)
                Spacer()
                if appState.totalTranscriptionCostUSD > 0 {
                    Text("Облако всего: \(OpenAITranscribePricing.format(appState.totalTranscriptionCostUSD))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Button("Очистить") {
                    appState.history = []
                }
                .disabled(appState.history.isEmpty)
            }
            .padding(.bottom, 8)

            if appState.history.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    Text("История пуста — здесь появятся распознанные записи")
                        .foregroundColor(.secondary)
                    Spacer()
                }
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(appState.history) { entry in
                            HistoryEntryRow(entry: entry, isCopied: copiedEntryID == entry.id) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(entry.text, forType: .string)
                                copiedEntryID = entry.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    if copiedEntryID == entry.id { copiedEntryID = nil }
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
    }
}

struct HistoryEntryRow: View {
    let entry: TranscriptionHistoryEntry
    let isCopied: Bool
    let onCopy: () -> Void

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d MMM, HH:mm"
        f.locale = Locale(identifier: "ru_RU")
        return f
    }()

    private var modeLabel: String {
        switch entry.asrMode {
        case "whisper": return "Whisper"
        case "gigaam": return "GigaAM"
        case "openai": return "GPT-4o"
        default: return entry.asrMode
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(Self.dateFormatter.string(from: entry.date))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(modeLabel)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundColor(.accentColor)
                    .clipShape(Capsule())
                if let tokens = entry.tokensTotal {
                    let cost = entry.costUSD.map { " · \(OpenAITranscribePricing.format($0))" } ?? ""
                    Text("\(tokens) ток.\(cost)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button(isCopied ? "Скопировано ✓" : "Копировать") { onCopy() }
                    .font(.caption)
            }
            Text(entry.text)
                .font(.system(size: 12))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(Color.gray.opacity(0.08))
        .cornerRadius(8)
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
