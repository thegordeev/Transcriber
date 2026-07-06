import Cocoa
import Carbon

/// Глобальный хоткей через Carbon RegisterEventHotKey.
/// НЕ требует Input Monitoring — работает только с Accessibility.
class HotkeyManager {
    private let appState: AppState
    private let onToggleRecording: () -> Void

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    init(
        appState: AppState,
        onToggleRecording: @escaping () -> Void
    ) {
        self.appState = appState
        self.onToggleRecording = onToggleRecording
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

            // Проверяем что это наш хоткей по сигнатуре
            guard hkID.signature == mgr.fourCharCode("TRNR"), hkID.id == 1 else { return noErr }

            DispatchQueue.main.async { mgr.onToggleRecording() }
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

    func unregister() {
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
