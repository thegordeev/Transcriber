import SwiftUI

@main
struct TranscriberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // Пустой placeholder — реальные настройки открываются через SettingsWindowController
        // LSUIElement=true скрывает приложение из Dock
        Settings { EmptyView() }
    }
}
