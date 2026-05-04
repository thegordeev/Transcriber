import Cocoa
import SwiftUI
import Combine

protocol MenuBarDelegate: AnyObject {
    func menuBarDidToggleRecording()
    func menuBarDidSelectModel(_ modelID: String)
    func menuBarDidRequestSettings()
    func menuBarDidRequestQuit()
}

class MenuBarManager: NSObject {
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private let appState: AppState
    private weak var delegate: MenuBarDelegate?
    private var cancellables = Set<AnyCancellable>()

    private let models: [(id: String, name: String)] = [
        ("whisper_large_v3_turbo", "Whisper large-v3-turbo (рекомендуется)"),
        ("whisper_large_v3", "Whisper large-v3"),
        ("v3_e2e_rnnt", "GigaAM v3 E2E RNNT"),
        ("v3_e2e_ctc",  "GigaAM v3 E2E CTC"),
        ("v3_rnnt",     "GigaAM v3 RNNT"),
        ("v3_ctc",      "GigaAM v3 CTC"),
    ]

    init(appState: AppState, delegate: MenuBarDelegate) {
        self.appState = appState
        self.delegate = delegate
        super.init()
        setupStatusItem()
        buildMenu()

        // Подписываемся на изменения AppState → обновляем меню
        appState.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // Небольшая задержка чтобы изменение уже применилось
                DispatchQueue.main.async { self?.buildMenu() }
            }
            .store(in: &cancellables)
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let icon = makeMenuBarIcon()
            icon.isTemplate = true
            button.image = icon
            button.toolTip = "Transcriber — ⌘+⌥+R"
        }
    }

    /// Создаёт иконку для menu bar из SVG-данных (звуковые волны).
    /// isTemplate = true позволяет macOS автоматически менять цвет под light/dark mode.
    private func makeMenuBarIcon() -> NSImage {
        let svgString = """
        <svg width="18" height="18" viewBox="0 0 80 80" fill="none" xmlns="http://www.w3.org/2000/svg">
        <path d="M39.5 8C44.9078 8 49.2917 22.3269 49.2917 40C49.2917 57.6731 44.9078 72 39.5 72C34.0923 72 29.7083 57.6731 29.7083 40C29.7083 22.3269 34.0923 8 39.5 8ZM23.7524 17.3333C27.0418 17.3337 29.7083 27.4818 29.7083 40C29.7083 52.5182 27.0418 62.6663 23.7524 62.6667C20.4629 62.6667 17.7957 52.5185 17.7957 40C17.7957 27.4815 20.4629 17.3333 23.7524 17.3333ZM55.2476 17.3333C58.5372 17.3333 61.2044 27.4815 61.2044 40C61.2044 52.5185 58.5372 62.6667 55.2476 62.6667C51.9582 62.6663 49.2917 52.5182 49.2917 40C49.2917 27.4818 51.9582 17.3337 55.2476 17.3333ZM14.2312 26C16.1999 26 17.7957 32.268 17.7957 40C17.7957 47.732 16.1999 54 14.2312 54C12.2625 53.9996 10.6667 47.7317 10.6667 40C10.6667 32.2683 12.2625 26.0004 14.2312 26ZM64.7688 26C66.7374 26.0003 68.3333 32.2683 68.3333 40C68.3333 47.7317 66.7374 53.9997 64.7688 54C62.8001 54 61.2044 47.732 61.2044 40C61.2044 32.268 62.8001 26 64.7688 26Z" fill="black"/>
        </svg>
        """
        if let data = svgString.data(using: .utf8),
           let image = NSImage(data: data) {
            image.size = NSSize(width: 18, height: 18)
            return image
        }
        // Fallback: буква T если SVG не загрузился
        let fallback = NSImage(size: NSSize(width: 18, height: 18))
        fallback.lockFocus()
        let str = NSAttributedString(string: "T", attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .bold),
            .foregroundColor: NSColor.black
        ])
        str.draw(at: NSPoint(x: 3, y: 1))
        fallback.unlockFocus()
        return fallback
    }

    func buildMenu() {
        menu = NSMenu()

        // Заголовок
        let titleItem = NSMenuItem(title: "Transcriber", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        menu.addItem(NSMenuItem.separator())

        // Статус
        let statusText: String
        switch appState.recordingState {
        case .idle:
            statusText = (appState.backendReady && appState.modelLoaded) ? "Готов (⌘+⌥+R)" : "Загрузка модели..."
        case .recording:
            statusText = "Запись... (⌘+⌥+R — стоп)"
        case .processing:
            statusText = "Обработка..."
        case .done:
            statusText = "Готов (⌘+⌥+R)"
        case .error(let msg):
            statusText = "Ошибка: \(msg)"
        }
        let statusMenuItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        menu.addItem(NSMenuItem.separator())

        // Кнопка записи — прямой запуск из меню
        let isRecording: Bool
        if case .recording = appState.recordingState { isRecording = true } else { isRecording = false }
        let recordTitle = isRecording ? "⏹ Остановить запись" : "🎙 Начать запись  (⌘⌥R)"
        let recordItem = NSMenuItem(
            title: recordTitle,
            action: #selector(toggleRecording),
            keyEquivalent: ""
        )
        recordItem.target = self
        recordItem.isEnabled = (appState.backendReady && appState.modelLoaded) || isRecording
        menu.addItem(recordItem)

        menu.addItem(NSMenuItem.separator())

        // Подменю моделей
        let modelMenu = NSMenu()
        for model in models {
            let item = NSMenuItem(
                title: model.name,
                action: #selector(selectModel(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = model.id
            item.state = appState.activeModelID == model.id ? .on : .off
            modelMenu.addItem(item)
        }
        let modelItem = NSMenuItem(title: "Модель", action: nil, keyEquivalent: "")
        modelItem.submenu = modelMenu
        menu.addItem(modelItem)

        menu.addItem(NSMenuItem.separator())

        // Настройки
        let settingsItem = NSMenuItem(
            title: "Настройки...",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        settingsItem.keyEquivalentModifierMask = .command
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        // Выход
        let quitItem = NSMenuItem(
            title: "Выйти из Transcriber",
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.keyEquivalentModifierMask = .command
        menu.addItem(quitItem)

        self.statusItem.menu = menu
    }

    // MARK: - Actions

    @objc private func toggleRecording() {
        delegate?.menuBarDidToggleRecording()
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let modelID = sender.representedObject as? String else { return }
        delegate?.menuBarDidSelectModel(modelID)
        if let submenu = sender.menu {
            for item in submenu.items {
                item.state = (item.representedObject as? String) == modelID ? .on : .off
            }
        }
    }

    @objc private func openSettings() {
        delegate?.menuBarDidRequestSettings()
    }

    @objc private func quit() {
        delegate?.menuBarDidRequestQuit()
    }
}
