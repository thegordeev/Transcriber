import Cocoa
import Carbon

/// Глобальный хоткей через Carbon RegisterEventHotKey.
/// НЕ требует Input Monitoring — работает только с Accessibility.
class HotkeyManager {
    private let appState: AppState
    private let onToggleRecording: () -> Void
    private let onEscape: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var escapeHotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    init(
        appState: AppState,
        onToggleRecording: @escaping () -> Void,
        onEscape: (() -> Void)? = nil
    ) {
        self.appState = appState
        self.onToggleRecording = onToggleRecording
        self.onEscape = onEscape
    }

    func register() {
        // Хоткей: ⌘+⌥+R (id = 1)
        let hotKeyID = EventHotKeyID(signature: fourCharCode("TRNR"), id: UInt32(1))
        let keyCode = UInt32(kVK_ANSI_R)
        let modifiers = UInt32(cmdKey | optionKey)

        let status = RegisterEventHotKey(
            keyCode, modifiers, hotKeyID,
            GetApplicationEventTarget(), 0, &hotKeyRef
        )
        guard status == noErr else {
            NSLog("❌ RegisterEventHotKey failed: %d", status)
            return
        }

        // Единый обработчик для всех наших горячих клавиш
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let callbackFn: EventHandlerUPP = { (_, theEvent, userDataPtr) -> OSStatus in
            guard let ptr = userDataPtr, let event = theEvent else { return noErr }
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(ptr).takeUnretainedValue()

            var hkID = EventHotKeyID()
            GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )

            // Проверяем что это наши хоткеи по сигнатуре
            guard hkID.signature == mgr.fourCharCode("TRNR") else { return noErr }

            switch hkID.id {
            case 1: // Основной хоткей ⌘+⌥+R
                DispatchQueue.main.async { mgr.onToggleRecording() }
            case 2: // Escape во время записи
                DispatchQueue.main.async { mgr.onEscape?() }
            default:
                break
            }
            return noErr
        }

        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(), callbackFn, 1, &eventSpec, selfPtr, &eventHandlerRef
        )
        if installStatus == noErr {
            NSLog("✅ HotkeyManager: ⌘+⌥+R зарегистрирован (Carbon API)")
        } else {
            NSLog("❌ InstallEventHandler failed: %d", installStatus)
        }
    }

    /// Регистрирует Escape как глобальный хоткей — вызывать при старте записи
    func registerEscape() {
        guard escapeHotKeyRef == nil else { return }
        let hotKeyID = EventHotKeyID(signature: fourCharCode("TRNR"), id: UInt32(2))
        let status = RegisterEventHotKey(
            UInt32(kVK_Escape), 0, hotKeyID,
            GetApplicationEventTarget(), 0, &escapeHotKeyRef
        )
        if status == noErr {
            NSLog("✅ HotkeyManager: Escape зарегистрирован")
        } else {
            NSLog("⚠️ HotkeyManager: Escape уже занят другим приложением (status %d)", status)
        }
    }

    /// Снимает регистрацию Escape — вызывать при остановке/отмене записи
    func unregisterEscape() {
        if let ref = escapeHotKeyRef {
            UnregisterEventHotKey(ref)
            escapeHotKeyRef = nil
        }
    }

    func unregister() {
        unregisterEscape()
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func fourCharCode(_ s: String) -> FourCharCode {
        var result: FourCharCode = 0
        for byte in s.utf8.prefix(4) {
            result = result << 8 + FourCharCode(byte)
        }
        return result
    }
}
