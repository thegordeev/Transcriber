import Foundation
import Combine

/// Центральное хранилище состояния приложения
class AppState: ObservableObject {
    static let defaultLLMEndpoint = "http://127.0.0.1:11434/v1/chat/completions"
    static let defaultLLMModel = "qwen3:14b"
    static let defaultLLMPrompt = """
Ты редактор транскрипции. У тебя есть два результата распознавания одного и того же аудио.

Задача:
- собрать один финальный текст;
- сохранить смысл сказанного;
- исправить только очевидные ошибки распознавания речи;
- восстановить пунктуацию и капитализацию;
- сохранить английские слова, названия продуктов, сайтов, приложений и UI-тексты на английском;
- не переводить английские вставки на русский;
- не добавлять факты, которых нет в вариантах;
- если варианты конфликтуют, предпочитай GigaAM для русского текста и Whisper для английских слов, брендов и коротких UI-фраз.

Верни только финальный текст без комментариев.
"""

    // MARK: - Состояние записи
    enum RecordingState {
        case idle
        case recording
        case processing
        case done
        case error(String)
    }

    @Published var recordingState: RecordingState = .idle
    @Published var recordingDuration: TimeInterval = 0
    @Published var audioLevel: Float = 0 // 0.0 - 1.0

    // MARK: - Настройки
    @Published var launchAtLogin: Bool {
        didSet { UserDefaults.standard.set(launchAtLogin, forKey: "launchAtLogin") }
    }
    @Published var hotkeyModifiers: UInt {
        didSet { UserDefaults.standard.set(hotkeyModifiers, forKey: "hotkeyModifiers") }
    }
    @Published var hotkeyKeyCode: UInt16 {
        didSet { UserDefaults.standard.set(Int(hotkeyKeyCode), forKey: "hotkeyKeyCode") }
    }
    @Published var maxRecordingDuration: TimeInterval {
        didSet { UserDefaults.standard.set(maxRecordingDuration, forKey: "maxRecordingDuration") }
    }
    @Published var restoreClipboard: Bool {
        didSet { UserDefaults.standard.set(restoreClipboard, forKey: "restoreClipboard") }
    }
    @Published var soundNotifications: Bool {
        didSet { UserDefaults.standard.set(soundNotifications, forKey: "soundNotifications") }
    }
    @Published var selectedInputDeviceID: String? {
        didSet { UserDefaults.standard.set(selectedInputDeviceID, forKey: "selectedInputDeviceID") }
    }
    @Published var llmPostprocessorEnabled: Bool {
        didSet { UserDefaults.standard.set(llmPostprocessorEnabled, forKey: "llmPostprocessorEnabled") }
    }
    @Published var llmPostprocessorEndpoint: String {
        didSet { UserDefaults.standard.set(llmPostprocessorEndpoint, forKey: "llmPostprocessorEndpoint") }
    }
    @Published var llmPostprocessorModel: String {
        didSet { UserDefaults.standard.set(llmPostprocessorModel, forKey: "llmPostprocessorModel") }
    }
    @Published var llmPostprocessorPrompt: String {
        didSet { UserDefaults.standard.set(llmPostprocessorPrompt, forKey: "llmPostprocessorPrompt") }
    }
    @Published var llmPostprocessorStatus: String = "Не проверено"

    // MARK: - Backend
    @Published var modelLoaded: Bool = false
    @Published var backendReady: Bool = false

    // MARK: - Последний результат
    @Published var lastTranscription: String = ""

    // MARK: - Init
    init() {
        let defaults = UserDefaults.standard

        self.launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        self.restoreClipboard = defaults.bool(forKey: "restoreClipboard")
        self.soundNotifications = defaults.object(forKey: "soundNotifications") as? Bool ?? true

        // Дефолтный хоткей: ⌘+R+E
        // Модификаторы: NSEvent.ModifierFlags.command = 1 << 20 = 1048576
        self.hotkeyModifiers = UInt(defaults.object(forKey: "hotkeyModifiers") as? UInt ?? 1048576)
        // KeyCode для 'E' = 14 (но мы храним комбинацию как ⌘+R, а E — второй ключ)
        // На практике используем другой подход — см. HotkeyManager
        self.hotkeyKeyCode = UInt16(defaults.object(forKey: "hotkeyKeyCode") as? Int ?? 14)

        self.maxRecordingDuration = defaults.object(forKey: "maxRecordingDuration") as? TimeInterval ?? 1200 // 20 мин
        self.selectedInputDeviceID = defaults.string(forKey: "selectedInputDeviceID")
        self.llmPostprocessorEnabled = defaults.object(forKey: "llmPostprocessorEnabled") as? Bool ?? false
        self.llmPostprocessorEndpoint = defaults.string(forKey: "llmPostprocessorEndpoint") ?? Self.defaultLLMEndpoint
        self.llmPostprocessorModel = defaults.string(forKey: "llmPostprocessorModel") ?? Self.defaultLLMModel
        self.llmPostprocessorPrompt = defaults.string(forKey: "llmPostprocessorPrompt") ?? Self.defaultLLMPrompt
    }
}
