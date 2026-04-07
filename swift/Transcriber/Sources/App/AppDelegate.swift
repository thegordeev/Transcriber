import Cocoa
import SwiftUI
import ServiceManagement
import AVFoundation

extension Notification.Name {
    static let launchAtLoginChanged = Notification.Name("launchAtLoginChanged")
}

class AppDelegate: NSObject, NSApplicationDelegate {
    // Состояние
    let appState = AppState()

    // Сервисы
    private var menuBarManager: MenuBarManager!
    private var hotkeyManager: HotkeyManager!
    private var audioRecorder: AudioRecorder!
    private var transcriptionService: TranscriptionService!
    private var textInserter: TextInserter!
    private var recordingPanel: RecordingPanelController!

    // Python backend process
    private var backendProcess: Process?

    // Приложение, которое было активно до начала записи
    private var previousFrontmostApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Инициализируем сервисы
        transcriptionService = TranscriptionService(appState: appState)
        audioRecorder = AudioRecorder(appState: appState)
        textInserter = TextInserter()
        hotkeyManager = HotkeyManager(appState: appState, onToggleRecording: { [weak self] in
            self?.toggleRecording()
        })
        menuBarManager = MenuBarManager(appState: appState, delegate: self)
        recordingPanel = RecordingPanelController(appState: appState, onStop: { [weak self] in
            self?.stopRecording()
        })

        // Запускаем Python-бэкенд
        startBackend()

        // Настраиваем автозагрузку
        updateLaunchAtLogin()

        // Слушаем изменения из Settings
        NotificationCenter.default.addObserver(
            forName: .launchAtLoginChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateLaunchAtLogin()
        }

        // Регистрируем хоткей
        hotkeyManager.register()

        // Запрашиваем разрешения
        requestPermissions()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopBackend()
        hotkeyManager.unregister()
    }

    // MARK: - Recording Flow

    func toggleRecording() {
        switch appState.recordingState {
        case .idle, .done, .error:
            startRecording()
        case .recording:
            stopRecording()
        case .processing:
            break // Игнорируем пока обрабатывается
        }
    }

    private func startRecording() {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        guard micStatus == .authorized else {
            if micStatus == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            }
            appState.recordingState = .error("Нет доступа к микрофону")
            recordingPanel.showError("Разрешите доступ к микрофону")
            NSLog("Transcriber startRecording blocked: microphone status=%ld", micStatus.rawValue)
            return
        }

        guard appState.backendReady else {
            recordingPanel.showError("Backend ещё запускается")
            NSLog("Transcriber startRecording blocked: backend not ready")
            return
        }

        guard appState.modelLoaded else {
            recordingPanel.showError("Модель ещё не загружена")
            NSLog("Transcriber startRecording blocked: model not loaded")
            return
        }

        // Сохраняем текущее активное приложение ДО показа панели,
        // чтобы после транскрипции вернуть в него фокус и вставить текст
        previousFrontmostApp = NSWorkspace.shared.frontmostApplication

        do {
            try audioRecorder.startRecording(
                deviceID: appState.selectedInputDeviceID,
                maxDuration: appState.maxRecordingDuration
            ) { [weak self] in
                // Автостоп по таймауту
                DispatchQueue.main.async {
                    self?.stopRecording()
                }
            }
        } catch {
            previousFrontmostApp = nil
            appState.recordingState = .error(error.localizedDescription)
            recordingPanel.showError(error.localizedDescription)
            NSLog("Transcriber startRecording failed: %@", error.localizedDescription)
            return
        }

        appState.recordingState = .recording
        appState.recordingDuration = 0
        appState.lastTranscription = ""
        NSLog("Transcriber recording started")

        if appState.soundNotifications {
            NSSound(named: "Tink")?.play()
        }

        recordingPanel.show()
    }

    private func stopRecording() {
        guard case .recording = appState.recordingState else { return }

        if appState.soundNotifications {
            NSSound(named: "Pop")?.play()
        }

        appState.recordingState = .processing
        recordingPanel.showProcessing()

        audioRecorder.stopRecording { [weak self] audioURL in
            guard let self = self, let audioURL = audioURL else {
                DispatchQueue.main.async {
                    self?.previousFrontmostApp = nil
                    self?.appState.recordingState = .error("Не удалось записать звук")
                    self?.recordingPanel.showError("Нет данных с микрофона")
                    NSLog("Transcriber stopRecording: no audio file produced")
                }
                return
            }

            let fileSize = (try? FileManager.default.attributesOfItem(atPath: audioURL.path)[.size] as? NSNumber)?.intValue ?? 0
            NSLog("Transcriber stopRecording: file=%@ size=%d", audioURL.path, fileSize)

            // Отправляем на распознавание
            self.transcriptionService.transcribe(audioURL: audioURL) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let rawText):
                        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                        NSLog("Transcriber transcription success: length=%ld", text.count)
                        guard !text.isEmpty else {
                            self.appState.recordingState = .error("Пустая транскрипция")
                            self.recordingPanel.showError("Речь не распознана")
                            try? FileManager.default.removeItem(at: audioURL)
                            NSLog("Transcriber transcription returned empty text")
                            return
                        }

                        self.appState.lastTranscription = text

                        // Возвращаем фокус в приложение, которое было активно до записи.
                        // Это нужно чтобы симуляция ⌘V попала в нужное текстовое поле,
                        // а не в панель записи или другое случайное окно.
                        if let prevApp = self.previousFrontmostApp, !prevApp.isTerminated {
                            prevApp.activate(options: .activateIgnoringOtherApps)
                        }
                        self.previousFrontmostApp = nil

                        let insertResult = self.textInserter.insertText(text, restoreClipboard: self.appState.restoreClipboard)
                        switch insertResult {
                        case .pasted:
                            self.appState.recordingState = .done
                            self.recordingPanel.showDone("Текст вставлен")
                        case .copiedOnly(let message):
                            self.appState.recordingState = .error(message)
                            self.recordingPanel.showError("Текст в буфере, но вставка запрещена")
                            NSLog("Transcriber paste skipped: %@", message)
                        case .failed(let message):
                            self.appState.recordingState = .error(message)
                            self.recordingPanel.showError(message)
                            NSLog("Transcriber paste failed: %@", message)
                        }

                        // Удаляем временный файл
                        try? FileManager.default.removeItem(at: audioURL)

                    case .failure(let error):
                        self.previousFrontmostApp = nil
                        self.appState.recordingState = .error(error.localizedDescription)
                        self.recordingPanel.showError("Ошибка: \(error.localizedDescription)")
                        try? FileManager.default.removeItem(at: audioURL)
                        NSLog("Transcriber transcription failed: %@", error.localizedDescription)
                    }
                }
            }
        }
    }

    // MARK: - Backend Management

    private func startBackend() {
        // 1. Встроенный бэкенд внутри .app bundle (проверяем, что папка реально существует)
        let bundledBackendDir: URL? = Bundle.main.resourceURL
            .flatMap { url -> URL? in
                let candidate = url.appendingPathComponent("python_backend")
                return FileManager.default.fileExists(atPath: candidate.appendingPathComponent("server.py").path)
                    ? candidate : nil
            }

        // 2. Dev-fallback: путь рядом с Package.swift (для разработки без бандлинга)
        let devBackendDir: URL? = {
            // Ищем backend/ рядом со swift/ папкой
            if let bundleURL = Bundle.main.bundleURL.deletingLastPathComponent()
                .deletingLastPathComponent() as URL? {
                let candidate = bundleURL.appendingPathComponent("backend")
                if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("server.py").path) {
                    return candidate
                }
            }
            // Абсолютный путь для разработки
            let absPath = URL(fileURLWithPath: "/Users/gordeev/Documents/Experiments/Кружок/Transcriber/backend")
            if FileManager.default.fileExists(atPath: absPath.appendingPathComponent("server.py").path) {
                return absPath
            }
            return nil
        }()

        let backendDir = bundledBackendDir ?? devBackendDir

        // Путь к Python: сначала встроенный venv, потом системный
        let venvPythonPath = URL(fileURLWithPath: "/Users/gordeev/Documents/Experiments/Кружок/Transcriber/build/python_env/bin/python3").path
        let pythonPath: String
        if let bundled = bundledBackendDir?.appendingPathComponent("bin/python3").path,
           FileManager.default.fileExists(atPath: bundled) {
            pythonPath = bundled
        } else if FileManager.default.fileExists(atPath: venvPythonPath) {
            pythonPath = venvPythonPath
        } else {
            pythonPath = "/usr/bin/python3"
        }

        let serverPath = backendDir?.appendingPathComponent("server.py").path
            ?? Bundle.main.path(forResource: "server", ofType: "py")
            ?? ""

        let process = Process()
        process.executableURL = URL(fileURLWithPath: pythonPath)
        process.arguments = [serverPath, "19876"]
        process.currentDirectoryURL = backendDir ?? Bundle.main.resourceURL

        // Настраиваем окружение: PYTHONPATH к site-packages внутри бандла
        var env = ProcessInfo.processInfo.environment
        if let backendDir = backendDir {
            // Находим папку site-packages (python3.x — версия может меняться)
            let libDir = backendDir.appendingPathComponent("lib")
            let sitePackages: String
            if let pythonLibs = try? FileManager.default.contentsOfDirectory(atPath: libDir.path),
               let pyDir = pythonLibs.first(where: { $0.hasPrefix("python3.") }) {
                sitePackages = libDir.appendingPathComponent("\(pyDir)/site-packages").path
            } else {
                sitePackages = libDir.appendingPathComponent("python3.13/site-packages").path
            }
            let existing = env["PYTHONPATH"] ?? ""
            env["PYTHONPATH"] = existing.isEmpty ? sitePackages : "\(sitePackages):\(existing)"
            // Убираем PYTHONHOME чтобы не конфликтовал со stdlib
            env.removeValue(forKey: "PYTHONHOME")
        }
        process.environment = env

        // Перенаправляем stdout/stderr в лог
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if let str = String(data: data, encoding: .utf8), !str.isEmpty {
                print("[Backend] \(str)", terminator: "")
            }
        }

        do {
            try process.run()
            backendProcess = process
            print("Python backend запущен (PID: \(process.processIdentifier))")
            NSLog("Transcriber backend started: pid=%d", process.processIdentifier)

            // Ждём готовности бэкенда
            checkBackendHealth(retries: 30) // 30 попыток по 1 сек = 30 сек
        } catch {
            print("Ошибка запуска backend: \(error)")
            NSLog("Transcriber backend start failed: %@", error.localizedDescription)
        }
    }

    private func checkBackendHealth(retries: Int) {
        guard retries > 0 else {
            print("Backend не ответил за отведённое время")
            return
        }

        transcriptionService.healthCheck { [weak self] health in
            if let health {
                DispatchQueue.main.async {
                    self?.appState.backendReady = true
                    self?.appState.modelLoaded = health.model_loaded
                    if health.model_loaded {
                        print("Backend готов к работе")
                        NSLog("Transcriber backend health ok: model loaded")
                    } else {
                        print("Backend доступен, но модель ещё не загружена")
                        NSLog("Transcriber backend health ok: model not loaded yet")
                    }
                }

                if health.model_loaded {
                    return
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                self?.checkBackendHealth(retries: retries - 1)
            }
        }
    }

    private func stopBackend() {
        backendProcess?.terminate()
        backendProcess = nil
    }

    // MARK: - Launch at Login

    func updateLaunchAtLogin() {
        if #available(macOS 13.0, *) {
            do {
                if appState.launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                print("Ошибка настройки автозагрузки: \(error)")
            }
        }
    }

    // MARK: - Permissions

    private func requestPermissions() {
        // Проверяем статус микрофона — запрашиваем ТОЛЬКО если не определено (первый запуск)
        // Если уже разрешено или отклонено — ничего не делаем
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        NSLog("Transcriber permissions: microphone=%ld accessibility=%@", micStatus.rawValue, TextInserter.isAccessibilityGranted ? "granted" : "missing")
        if micStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }
        if !TextInserter.isAccessibilityGranted {
            TextInserter.requestAccessibility()
        }
        // Accessibility и Input Monitoring — уже запрошены через HotkeyManager.register()
    }

    private func showPermissionAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Открыть настройки")
        alert.addButton(withTitle: "Позже")

        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
        }
    }
}

// MARK: - MenuBarDelegate
extension AppDelegate: MenuBarDelegate {
    func menuBarDidToggleRecording() {
        toggleRecording()
    }

    func menuBarDidSelectModel(_ modelID: String) {
        appState.activeModelID = modelID
        appState.modelLoaded = false
        transcriptionService.activateModel(modelID: modelID) { [weak self] success in
            DispatchQueue.main.async {
                self?.appState.modelLoaded = success
            }
        }
    }

    func menuBarDidRequestSettings() {
        SettingsWindowController.show(appState: appState)
    }

    func menuBarDidRequestQuit() {
        NSApplication.shared.terminate(nil)
    }
}
