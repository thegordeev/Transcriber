import Foundation
import Combine

/// Центральное хранилище состояния приложения
class AppState: ObservableObject {
    static let defaultLLMEndpoint = "https://api.openai.com/v1/chat/completions"
    static let defaultLLMModel = "gpt-4o-mini"
    static let defaultLLMPrompt = "Слей две транскрипции одного аудио. Исправь только явные ASR-ошибки, пунктуацию и регистр. Русский бери из GigaAM, английские слова/бренды/UI из Whisper. Не добавляй факты. Верни только итоговый текст."
    static let defaultFillerWords = "э-э, эм, ну, вот, значит, как бы, короче, типа, вообще-то, собственно, допустим, получается, понимаешь, слушай, ага, угу, ладно, хорошо, в общем, то есть"
    private static let llmAPIKeyAccount = "llmPostprocessorAPIKey"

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
    @Published var audioLevel: Float = 0

    // MARK: - Основные настройки
    @Published var launchAtLogin: Bool {
        didSet { UserDefaults.standard.set(launchAtLogin, forKey: "launchAtLogin") }
    }
    @Published var hotkeyModifiers: UInt {
        didSet { UserDefaults.standard.set(hotkeyModifiers, forKey: "hotkeyModifiers") }
    }
    @Published var hotkeyKeyCode: UInt16 {
        didSet { UserDefaults.standard.set(hotkeyKeyCode, forKey: "hotkeyKeyCode") }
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

    // MARK: - ASR настройки
    /// "dual" | "whisper" | "gigaam"
    @Published var selectedASRMode: String {
        didSet { UserDefaults.standard.set(selectedASRMode, forKey: "selectedASRMode") }
    }

    // MARK: - Локальная очистка
    @Published var localCleanupEnabled: Bool {
        didSet { UserDefaults.standard.set(localCleanupEnabled, forKey: "localCleanupEnabled") }
    }
    @Published var localFillerWords: String {
        didSet { UserDefaults.standard.set(localFillerWords, forKey: "localFillerWords") }
    }

    // MARK: - LLM настройки
    @Published var llmPostprocessorEnabled: Bool {
        didSet { UserDefaults.standard.set(llmPostprocessorEnabled, forKey: "llmPostprocessorEnabled") }
    }
    @Published var llmPostprocessorEndpoint: String {
        didSet { UserDefaults.standard.set(llmPostprocessorEndpoint, forKey: "llmPostprocessorEndpoint") }
    }
    @Published var llmPostprocessorModel: String {
        didSet { UserDefaults.standard.set(llmPostprocessorModel, forKey: "llmPostprocessorModel") }
    }
    @Published var llmPostprocessorAPIKey: String {
        didSet { KeychainService.shared.save(llmPostprocessorAPIKey, account: Self.llmAPIKeyAccount) }
    }
    @Published var llmPostprocessorPrompt: String {
        didSet { UserDefaults.standard.set(llmPostprocessorPrompt, forKey: "llmPostprocessorPrompt") }
    }
    @Published var llmMaxOutputTokens: Int {
        didSet { UserDefaults.standard.set(llmMaxOutputTokens, forKey: "llmMaxOutputTokens") }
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

        self.hotkeyModifiers = UInt(defaults.object(forKey: "hotkeyModifiers") as? UInt ?? 1048576)
        self.hotkeyKeyCode = UInt16(defaults.object(forKey: "hotkeyKeyCode") as? Int ?? 14)

        self.maxRecordingDuration = defaults.object(forKey: "maxRecordingDuration") as? TimeInterval ?? 1200
        self.selectedInputDeviceID = defaults.string(forKey: "selectedInputDeviceID")
        self.selectedASRMode = defaults.string(forKey: "selectedASRMode") ?? "dual"

        self.localCleanupEnabled = defaults.object(forKey: "localCleanupEnabled") as? Bool ?? false
        self.localFillerWords = defaults.string(forKey: "localFillerWords") ?? Self.defaultFillerWords

        self.llmPostprocessorEnabled = defaults.object(forKey: "llmPostprocessorEnabled") as? Bool ?? false

        // Мигрируем устаревший endpoint если он был /responses
        let savedEndpoint = defaults.string(forKey: "llmPostprocessorEndpoint") ?? Self.defaultLLMEndpoint
        self.llmPostprocessorEndpoint = savedEndpoint

        let savedModel = defaults.string(forKey: "llmPostprocessorModel") ?? Self.defaultLLMModel
        self.llmPostprocessorModel = savedModel

        self.llmPostprocessorAPIKey = KeychainService.shared.load(account: Self.llmAPIKeyAccount)
        self.llmPostprocessorPrompt = defaults.string(forKey: "llmPostprocessorPrompt") ?? Self.defaultLLMPrompt
        self.llmMaxOutputTokens = defaults.object(forKey: "llmMaxOutputTokens") as? Int ?? 1024
    }

    /// Явное сохранение всех настроек (вызывается при закрытии окна настроек)
    func saveAllSettings() {
        UserDefaults.standard.set(llmPostprocessorPrompt, forKey: "llmPostprocessorPrompt")
        UserDefaults.standard.set(localFillerWords, forKey: "localFillerWords")
        UserDefaults.standard.set(llmMaxOutputTokens, forKey: "llmMaxOutputTokens")
        UserDefaults.standard.synchronize()
    }
}
