import Cocoa
import Carbon

/// Вставляет распознанный текст в активное поле ввода любого приложения.
/// Использует NSPasteboard + программную симуляцию ⌘+V.
class TextInserter {
    enum InsertResult {
        case pasted
        case copiedOnly(String)
        case failed(String)
    }

    /// Вставляет текст в текущее активное поле ввода
    /// - Parameters:
    ///   - text: текст для вставки
    ///   - restoreClipboard: восстановить предыдущее содержимое буфера после вставки
    func insertText(_ text: String, restoreClipboard: Bool = false) -> InsertResult {
        let pasteboard = NSPasteboard.general
        let sanitizedText = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !sanitizedText.isEmpty else {
            NSLog("Transcriber insertText: empty text")
            return .failed("Пустой текст для вставки")
        }

        // Сохраняем текущий буфер если нужно
        var previousContents: [NSPasteboard.PasteboardType: Data]? = nil
        if restoreClipboard {
            previousContents = savePasteboard(pasteboard)
        }

        // Помещаем текст в буфер обмена
        pasteboard.clearContents()
        let didSetString = pasteboard.setString(sanitizedText, forType: .string)
        if !didSetString && !pasteboard.writeObjects([sanitizedText as NSString]) {
            NSLog("Transcriber insertText: failed to write text to pasteboard")
            return .failed("Не удалось записать текст в буфер обмена")
        }

        guard pasteboard.string(forType: .string) == sanitizedText else {
            NSLog("Transcriber insertText: pasteboard verification failed")
            return .failed("Буфер обмена не сохранил распознанный текст")
        }

        // Задержка чтобы:
        // 1. Буфер обмена успел обновиться
        // 2. Предыдущее приложение успело получить фокус обратно (AppDelegate его активирует перед вызовом)
        usleep(150_000) // 150ms

        guard Self.isAccessibilityGranted else {
            NSLog("Transcriber insertText: Accessibility missing, text copied only")
            return .copiedOnly("Текст скопирован в буфер, но вставка требует Accessibility")
        }

        // Симулируем ⌘+V
        simulatePaste()
        NSLog("Transcriber insertText: paste event posted, text length=%ld", sanitizedText.count)

        // Восстанавливаем буфер через 2 секунды только если он был непустым.
        // Если буфер до записи был пустым — не стираем транскрипцию, иначе при ручном
        // копировании пользователь получит пустоту.
        if restoreClipboard, let prev = previousContents, !prev.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self.restorePasteboard(pasteboard, contents: prev)
            }
        }

        return .pasted
    }

    /// Проверяет, есть ли доступ к Accessibility API
    static var isAccessibilityGranted: Bool {
        return AXIsProcessTrusted()
    }

    /// Запрашивает доступ к Accessibility с диалогом
    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): kCFBooleanTrue!] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Private

    /// Симулирует нажатие ⌘+V через CGEvent
    private func simulatePaste() {
        let source = CGEventSource(stateID: .hidSystemState)

        // Key down: V (keycode 9) с Command
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true) else { return }
        keyDown.flags = .maskCommand

        // Key up
        guard let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return }
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    /// Сохраняет содержимое буфера обмена
    private func savePasteboard(_ pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType: Data] {
        var contents: [NSPasteboard.PasteboardType: Data] = [:]
        guard let items = pasteboard.pasteboardItems else { return contents }

        for item in items {
            for type in item.types {
                if let data = item.data(forType: type) {
                    contents[type] = data
                }
            }
        }
        return contents
    }

    /// Восстанавливает содержимое буфера обмена
    private func restorePasteboard(_ pasteboard: NSPasteboard, contents: [NSPasteboard.PasteboardType: Data]) {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        for (type, data) in contents {
            item.setData(data, forType: type)
        }
        pasteboard.writeObjects([item])
    }
}
