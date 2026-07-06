import Foundation
import Combine

/// Статус загрузки одной модели (приходит из /health бэкенда)
struct ModelLoadStatus: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let state: String  // not_loaded | downloading | loading | loaded | error
    let progress: Double
    let message: String
    let estimated_sec: Double?
}

/// Центральное хранилище состояния приложения
class AppState: ObservableObject {
    static let defaultFillerWords = "э-э, эм, ну, вот, значит, как бы, короче, типа, вообще-то, собственно, допустим, получается, понимаешь, слушай, ага, угу, ладно, хорошо, в общем, то есть"
    // Аккаунт в Keychain оставлен со старым именем, чтобы не потерять сохранённый ключ
    private static let openAIAPIKeyAccount = "llmPostprocessorAPIKey"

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
    /// UID устройства ввода (стабилен между перезагрузками), nil = системный по умолчанию
    @Published var selectedInputDeviceID: String? {
        didSet { UserDefaults.standard.set(selectedInputDeviceID, forKey: "selectedInputDeviceUID") }
    }

    // MARK: - ASR настройки
    /// "whisper" | "gigaam" | "openai"
    @Published var selectedASRMode: String {
        didSet { UserDefaults.standard.set(selectedASRMode, forKey: "selectedASRMode") }
    }

    // MARK: - OpenAI (для облачного GPT-4o Transcribe)
    @Published var openAIAPIKey: String {
        didSet { KeychainService.shared.save(openAIAPIKey, account: Self.openAIAPIKeyAccount) }
    }

    // MARK: - Подсчёт токенов облачного распознавания
    @Published var lastTranscriptionTokens: Int? = nil
    @Published var totalTranscriptionTokens: Int {
        didSet { UserDefaults.standard.set(totalTranscriptionTokens, forKey: "totalTranscriptionTokens") }
    }

    // MARK: - Локальная очистка
    @Published var localCleanupEnabled: Bool {
        didSet { UserDefaults.standard.set(localCleanupEnabled, forKey: "localCleanupEnabled") }
    }
    @Published var localFillerWords: String {
        didSet { UserDefaults.standard.set(localFillerWords, forKey: "localFillerWords") }
    }

    // MARK: - Backend
    @Published var backendReady: Bool = false
    @Published var modelStatuses: [ModelLoadStatus] = []

    /// Готова ли модель для текущего режима ASR
    var readyForCurrentMode: Bool {
        guard backendReady else { return false }
        switch selectedASRMode {
        case "openai":
            return true
        case "whisper":
            return modelStatuses.first(where: { $0.id == "whisper_large_v3" })?.state == "loaded"
        case "gigaam":
            return modelStatuses.first(where: { $0.id == "v3_e2e_rnnt" })?.state == "loaded"
        default:
            return false
        }
    }

    /// Статус модели текущего режима (для прогресс-бара), nil для облачного режима
    var currentModeModelStatus: ModelLoadStatus? {
        switch selectedASRMode {
        case "whisper": return modelStatuses.first(where: { $0.id == "whisper_large_v3" })
        case "gigaam": return modelStatuses.first(where: { $0.id == "v3_e2e_rnnt" })
        default: return nil
        }
    }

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
        // Раньше хранился числовой AudioDeviceID — он менялся после перезагрузки.
        // Теперь храним стабильный UID под новым ключом; старое значение игнорируем.
        self.selectedInputDeviceID = defaults.string(forKey: "selectedInputDeviceUID")

        // Режим "dual" удалён в v2.1 — мигрируем на whisper
        let savedMode = defaults.string(forKey: "selectedASRMode") ?? "whisper"
        self.selectedASRMode = savedMode == "dual" ? "whisper" : savedMode

        self.localCleanupEnabled = defaults.object(forKey: "localCleanupEnabled") as? Bool ?? false
        self.localFillerWords = defaults.string(forKey: "localFillerWords") ?? Self.defaultFillerWords

        self.openAIAPIKey = KeychainService.shared.load(account: Self.openAIAPIKeyAccount)
        self.totalTranscriptionTokens = defaults.object(forKey: "totalTranscriptionTokens") as? Int ?? 0
    }

    /// Явное сохранение всех настроек (вызывается при закрытии окна настроек)
    func saveAllSettings() {
        UserDefaults.standard.set(localFillerWords, forKey: "localFillerWords")
        UserDefaults.standard.synchronize()
    }
}
