import SwiftUI
import AVFoundation

/// Окно настроек приложения с тремя вкладками
struct SettingsView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        TabView {
            GeneralSettingsTab()
                .environmentObject(appState)
                .tabItem {
                    Label("Основные", systemImage: "gear")
                }

            ProcessingSettingsTab()
                .environmentObject(appState)
                .tabItem {
                    Label("Обработка", systemImage: "brain")
                }
        }
        .frame(width: 560, height: 520)
    }
}

// MARK: - Вкладка «Основные»

struct GeneralSettingsTab: View {
    @EnvironmentObject var appState: AppState
    @State private var inputDevices: [(id: String, name: String)] = []
    @State private var isRecordingHotkey = false

    var body: some View {
        Form {
            // Автозагрузка
            Toggle("Запускать вместе с системой", isOn: $appState.launchAtLogin)
                .onChange(of: appState.launchAtLogin) { _ in
                    NotificationCenter.default.post(name: .launchAtLoginChanged, object: nil)
                }

            Divider()

            // Горячая клавиша
            HStack {
                Text("Горячая клавиша:")
                Spacer()
                HotkeyRecorderView(
                    isRecording: $isRecordingHotkey,
                    currentHotkey: "⌘+⌥+R"
                )
            }

            Divider()

            // Источник ввода (микрофон)
            Picker("Микрофон:", selection: Binding(
                get: { appState.selectedInputDeviceID ?? "default" },
                set: { appState.selectedInputDeviceID = $0 == "default" ? nil : $0 }
            )) {
                ForEach(inputDevices, id: \.id) { device in
                    Text(device.name).tag(device.id)
                }
            }

            Divider()

            // Длительность записи
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Макс. длительность записи:")
                    Spacer()
                    Text(formatDuration(appState.maxRecordingDuration))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: $appState.maxRecordingDuration,
                    in: 30...1200,
                    step: 30
                )
            }

            Divider()

            Toggle("Звуковые уведомления", isOn: $appState.soundNotifications)
        }
        .padding(20)
        .onAppear {
            loadInputDevices()
        }
    }

    private func loadInputDevices() {
        inputDevices = AudioRecorder.availableInputDevices()
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        if secs == 0 {
            return "\(mins) мин"
        }
        return "\(mins) мин \(secs) сек"
    }
}

// MARK: - Виджет записи горячей клавиши

struct HotkeyRecorderView: View {
    @Binding var isRecording: Bool
    var currentHotkey: String

    var body: some View {
        Button(action: {
            isRecording.toggle()
        }) {
            Text(isRecording ? "Нажмите комбинацию..." : currentHotkey)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isRecording ? Color.accentColor : Color.gray.opacity(0.5), lineWidth: 1)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isRecording ? Color.accentColor.opacity(0.1) : Color.clear)
                        )
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Вкладка «Обработка»

struct ProcessingSettingsTab: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Распознавание и редактор")
                .font(.headline)

            Text("ASR-стек фиксирован: Whisper large-v3 + GigaAM v3 E2E RNNT. Оба варианта передаются редактору, если он включен.")
                .font(.caption)
                .foregroundColor(.secondary)

            Toggle("Улучшать результат через LLM", isOn: $appState.llmPostprocessorEnabled)

            HStack {
                Text("Статус LLM:")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(appState.llmPostprocessorStatus)
                    .font(.caption)
                Spacer()
                Button("Проверить") {
                    checkLLM()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Endpoint")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField("OpenAI-compatible endpoint", text: $appState.llmPostprocessorEndpoint)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Модель")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField("gpt-5.4-nano", text: $appState.llmPostprocessorModel)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("OpenAI API key")
                    .font(.caption)
                    .foregroundColor(.secondary)
                SecureField("sk-...", text: $appState.llmPostprocessorAPIKey)
                    .textFieldStyle(.roundedBorder)
                Text("Ключ хранится в Keychain и не попадает в настройки приложения.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Промпт редактора")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextEditor(text: $appState.llmPostprocessorPrompt)
                    .font(.system(size: 12))
                    .frame(minHeight: 240)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.gray.opacity(0.25), lineWidth: 1)
                    )
            }

            HStack {
                Button("Сбросить промпт") {
                    appState.llmPostprocessorPrompt = AppState.defaultLLMPrompt
                }
                Spacer()
                Text("Если LLM недоступна, текст вернется без улучшения.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(20)
        .onAppear {
            checkLLM()
        }
        .onChange(of: appState.llmPostprocessorEnabled) { _ in
            checkLLM()
        }
        .onChange(of: appState.llmPostprocessorEndpoint) { _ in
            checkLLM()
        }
        .onChange(of: appState.llmPostprocessorModel) { _ in
            checkLLM()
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
                appState.llmPostprocessorStatus = health.ok ? "Доступна: \(health.model)" : "Недоступна"
            }
        }
    }
}
