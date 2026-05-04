import Cocoa

/// Копирует распознанный текст в системный буфер обмена.
class TextInserter {
    enum CopyResult {
        case copied
        case failed(String)
    }

    func copyText(_ text: String) -> CopyResult {
        let pasteboard = NSPasteboard.general
        let sanitizedText = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !sanitizedText.isEmpty else {
            NSLog("Transcriber copyText: empty text")
            return .failed("Пустой текст для копирования")
        }

        // Помещаем текст в буфер обмена
        pasteboard.clearContents()
        let didSetString = pasteboard.setString(sanitizedText, forType: .string)
        if !didSetString && !pasteboard.writeObjects([sanitizedText as NSString]) {
            NSLog("Transcriber copyText: failed to write text to pasteboard")
            return .failed("Не удалось записать текст в буфер обмена")
        }

        guard pasteboard.string(forType: .string) == sanitizedText else {
            NSLog("Transcriber copyText: pasteboard verification failed")
            return .failed("Буфер обмена не сохранил распознанный текст")
        }

        NSLog("Transcriber copyText: text copied, length=%ld", sanitizedText.count)
        return .copied
    }
}
