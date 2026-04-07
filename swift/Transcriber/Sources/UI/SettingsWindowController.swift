import Cocoa
import SwiftUI

/// Контроллер окна настроек. Создаётся вручную — надёжнее чем SwiftUI Settings scene
/// для LSUIElement-приложений (menu bar apps).
class SettingsWindowController: NSWindowController, NSWindowDelegate {

    private static var shared: SettingsWindowController?

    static func show(appState: AppState) {
        if shared == nil {
            shared = SettingsWindowController(appState: appState)
        }
        // Временно активируем приложение чтобы окно было поверх других
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        shared?.showWindow(nil)
        shared?.window?.makeKeyAndOrderFront(nil)
    }

    init(appState: AppState) {
        // Создаём NSWindow вручную
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 380),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Настройки — Transcriber"
        window.center()
        window.isReleasedWhenClosed = false

        // Встраиваем SwiftUI-вьюху
        let hostingController = NSHostingController(
            rootView: SettingsView().environmentObject(appState)
        )
        window.contentViewController = hostingController

        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        // Возвращаем режим menu bar (без иконки в Dock) после закрытия
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
