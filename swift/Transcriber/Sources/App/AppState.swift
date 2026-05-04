import Foundation
import Combine

/// Центральное хранилище состояния приложения
class AppState: ObservableObject {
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

    // MARK: - Модель
    @Published var activeModelID: String {
        didSet { UserDefaults.standard.set(activeModelID, forKey: "activeModelID") }
    }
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
        self.activeModelID = defaults.string(forKey: "activeModelID") ?? "whisper_large_v3_turbo"
    }
}
