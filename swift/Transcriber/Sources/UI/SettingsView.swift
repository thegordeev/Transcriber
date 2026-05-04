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

            ModelSettingsTab()
                .environmentObject(appState)
                .tabItem {
                    Label("Модель", systemImage: "brain")
                }
        }
        .frame(width: 480, height: 360)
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

// MARK: - Вкладка «Модель»

struct ModelSettingsTab: View {
    @EnvironmentObject var appState: AppState
    @State private var models: [ModelDisplayInfo] = defaultModels

    struct ModelDisplayInfo: Identifiable {
        let id: String
        let name: String
        let description: String
        let sizeMB: Int
        var isDownloaded: Bool
        var isActive: Bool
    }

    static let defaultModels: [ModelDisplayInfo] = [
        ModelDisplayInfo(id: "whisper_large_v3_turbo", name: "Whisper large-v3-turbo",
                         description: "Лучший вариант для Apple Silicon: быстрая модель со встроенной пунктуацией. Рекомендуется.",
                         sizeMB: 1500, isDownloaded: false, isActive: true),
        ModelDisplayInfo(id: "whisper_large_v3", name: "Whisper large-v3",
                         description: "Полная large-v3 без turbo. Точнее на сложной речи, но медленнее и тяжелее.",
                         sizeMB: 3100, isDownloaded: false, isActive: false),
        ModelDisplayInfo(id: "v3_e2e_rnnt", name: "GigaAM v3 E2E RNNT",
                         description: "End-to-end модель со встроенной пунктуацией.",
                         sizeMB: 450, isDownloaded: false, isActive: false),
        ModelDisplayInfo(id: "v3_e2e_ctc", name: "GigaAM v3 E2E CTC",
                         description: "End-to-end CTC-модель. Быстрее, чуть менее точная.",
                         sizeMB: 450, isDownloaded: false, isActive: false),
        ModelDisplayInfo(id: "v3_rnnt", name: "GigaAM v3 RNNT",
                         description: "Базовая RNNT без встроенной пунктуации.",
                         sizeMB: 450, isDownloaded: false, isActive: false),
        ModelDisplayInfo(id: "v3_ctc", name: "GigaAM v3 CTC",
                         description: "Базовая CTC без встроенной пунктуации.",
                         sizeMB: 450, isDownloaded: false, isActive: false),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Модели распознавания речи")
                .font(.headline)
                .padding(.bottom, 8)

            Text("Whisper MLX — основной движок для Apple Silicon. GigaAM-модели доступны как альтернатива.")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.bottom, 16)

            // Список моделей
            ForEach(models) { model in
                ModelRowView(
                    model: model,
                    isSelected: appState.activeModelID == model.id,
                    onSelect: {
                        appState.activeModelID = model.id
                        NotificationCenter.default.post(
                            name: .transcriptionModelChanged,
                            object: model.id
                        )
                    }
                )
                if model.id != models.last?.id {
                    Divider().padding(.vertical, 4)
                }
            }

            Spacer()

            // Информация о хранилище
            HStack {
                Image(systemName: "internaldrive")
                    .foregroundColor(.secondary)
                Text("Whisper: ~/.cache/whisper_mlx/ · GigaAM: ~/.cache/gigaam/")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(20)
    }
}

struct ModelRowView: View {
    let model: ModelSettingsTab.ModelDisplayInfo
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // Радиокнопка
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundColor(isSelected ? .accentColor : .secondary)
                .font(.system(size: 18))
                .onTapGesture { onSelect() }

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(model.name)
                        .font(.system(size: 13, weight: .medium))

                    if isSelected {
                        Text("Активна")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.2))
                            .cornerRadius(4)
                    }
                }

                Text(model.description)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text("~\(model.sizeMB) МБ")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
    }
}
