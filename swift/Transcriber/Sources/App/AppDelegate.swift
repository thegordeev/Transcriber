import Cocoa
import SwiftUI
import ServiceManagement
import AVFoundation
import Combine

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
    private var cancellables = Set<AnyCancellable>()

    // Python backend process
    private var backendProcess: Process?
    private var healthPollingActive = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Инициализируем сервисы
        transcriptionService = TranscriptionService(appState: appState)
        audioRecorder = AudioRecorder(appState: appState)
        textInserter = TextInserter()
        hotkeyManager = HotkeyManager(
            appState: appState,
            onToggleRecording: { [weak self] in self?.toggleRecording() }
        )
        menuBarManager = MenuBarManager(appState: appState, delegate: self)
        // Кнопка Stop в панели = отмена: запись выбрасывается, ничего не отправляется
        recordingPanel = RecordingPanelController(appState: appState, onStop: { [weak self] in
            self?.cancelRecording()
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

        // Смена режима ASR → просим бэкенд подгрузить нужную модель
        appState.$selectedASRMode
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in
                self?.prepareModelsForCurrentMode(mode)
            }
            .store(in: &cancellables)

        // Регистрируем хоткей
        hotkeyManager.register()

        // Запрашиваем разрешения
        requestPermissions()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.saveAllSettings()
        stopBackend()
        hotkeyManager.unregister()
    }

    // MARK: - Recording Flow

    func toggleRecording() {
        switch appState.recordingState {
        case .idle, .done, .error:
            startRecording()
        case .recording:
            finishRecording()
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

        if appState.selectedASRMode == "openai" && appState.openAIAPIKey.trimmingCharacters(in: .whitespaces).isEmpty {
            recordingPanel.showError("Добавьте OpenAI API key в настройках")
            NSLog("Transcriber startRecording blocked: no OpenAI API key")
            return
        }

        guard appState.readyForCurrentMode else {
            let progress = appState.currentModeModelStatus.map { Int($0.progress * 100) } ?? 0
            recordingPanel.showError("Модель загружается… \(progress)%")
            NSLog("Transcriber startRecording blocked: model not loaded")
            return
        }

        do {
            try audioRecorder.startRecording(
                deviceID: appState.selectedInputDeviceID,
                maxDuration: appState.maxRecordingDuration
            ) { [weak self] in
                // Автостоп по таймауту — завершает запись и отправляет на распознавание
                DispatchQueue.main.async {
                    self?.finishRecording()
                }
            }
        } catch {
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

    /// Отмена записи (кнопка Stop в панели): аудио выбрасывается,
    /// ничего не отправляется ни на локальные модели, ни в облако.
    private func cancelRecording() {
        guard case .recording = appState.recordingState else { return }

        if appState.soundNotifications {
            NSSound(named: "Bottle")?.play()
        }

        appState.recordingState = .idle
        recordingPanel.showCancelled()

        audioRecorder.stopRecording { audioURL in
            if let audioURL {
                try? FileManager.default.removeItem(at: audioURL)
            }
            NSLog("Transcriber recording cancelled, audio discarded")
        }
    }

    /// Завершение записи (⌘+⌥+R повторно): аудио отправляется на распознавание
    private func finishRecording() {
        guard case .recording = appState.recordingState else { return }

        if appState.soundNotifications {
            NSSound(named: "Pop")?.play()
        }

        appState.recordingState = .processing
        recordingPanel.showProcessing()

        audioRecorder.stopRecording { [weak self] audioURL in
            guard let self = self, let audioURL = audioURL else {
                DispatchQueue.main.async {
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
                    case .success(let transcriptionResult):
                        let text = transcriptionResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        NSLog("Transcriber transcription success: length=%ld", text.count)
                        guard !text.isEmpty else {
                            self.appState.recordingState = .error("Пустая транскрипция")
                            self.recordingPanel.showError("Речь не распознана")
                            try? FileManager.default.removeItem(at: audioURL)
                            NSLog("Transcriber transcription returned empty text")
                            return
                        }

                        self.appState.lastTranscription = text

                        // Токены и стоимость облачного распознавания
                        var costUSD: Double? = nil
                        if let tokens = transcriptionResult.tokensTotal {
                            self.appState.lastTranscriptionTokens = tokens
                            self.appState.totalTranscriptionTokens += tokens
                            costUSD = OpenAITranscribePricing.cost(
                                inputAudio: transcriptionResult.tokensInputAudio,
                                inputText: transcriptionResult.tokensInputText,
                                inputTotal: transcriptionResult.tokensInput,
                                output: transcriptionResult.tokensOutput
                            )
                            self.appState.lastTranscriptionCostUSD = costUSD
                            if let costUSD {
                                self.appState.totalTranscriptionCostUSD += costUSD
                            }
                        } else {
                            self.appState.lastTranscriptionTokens = nil
                            self.appState.lastTranscriptionCostUSD = nil
                        }

                        // История: последние 10 транскрибаций
                        self.appState.addToHistory(
                            text: text,
                            asrMode: self.appState.selectedASRMode,
                            tokensTotal: transcriptionResult.tokensTotal,
                            costUSD: costUSD
                        )

                        let copyResult = self.textInserter.copyText(text)
                        switch copyResult {
                        case .copied:
                            self.appState.recordingState = .done
                            var message = "Скопировано"
                            if let tokens = transcriptionResult.tokensTotal {
                                message = "Скопировано · \(tokens) ток."
                            }
                            self.recordingPanel.showDone(message)
                        case .failed(let message):
                            self.appState.recordingState = .error(message)
                            self.recordingPanel.showError(message)
                            NSLog("Transcriber copy failed: %@", message)
                        }

                        // Удаляем временный файл
                        try? FileManager.default.removeItem(at: audioURL)

                    case .failure(let error):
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
            let absPath = URL(fileURLWithPath: "/Volumes/THUNDERBOLT/Work/Transcriber/backend")
            if FileManager.default.fileExists(atPath: absPath.appendingPathComponent("server.py").path) {
                return absPath
            }
            return nil
        }()

        let backendDir = bundledBackendDir ?? devBackendDir

        // Путь к Python: сначала встроенный venv, потом системный
        let venvPythonPath = URL(fileURLWithPath: "/Volumes/THUNDERBOLT/Work/Transcriber/build/python_env/bin/python3").path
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
        env["PYTHONDONTWRITEBYTECODE"] = "1"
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

            // Ждём готовности бэкенда и следим за прогрессом загрузки модели
            startHealthPolling()
        } catch {
            print("Ошибка запуска backend: \(error)")
            NSLog("Transcriber backend start failed: %@", error.localizedDescription)
        }
    }

    /// Просит бэкенд загрузить модель для режима и следит за прогрессом
    private func prepareModelsForCurrentMode(_ mode: String? = nil) {
        let mode = mode ?? appState.selectedASRMode
        transcriptionService.prepareModels(mode: mode) { [weak self] health in
            DispatchQueue.main.async {
                if let health {
                    self?.appState.modelStatuses = health.models
                }
                self?.startHealthPolling()
            }
        }
    }

    /// Опрашивает /health раз в секунду, пока модель текущего режима не загрузится.
    /// Обновляет appState.modelStatuses — от этого живут прогресс-бары в UI.
    private func startHealthPolling() {
        guard !healthPollingActive else { return }
        healthPollingActive = true
        pollHealth(remaining: 600) // максимум 10 минут (первое скачивание модели)
    }

    private func pollHealth(remaining: Int) {
        guard remaining > 0 else {
            healthPollingActive = false
            NSLog("Transcriber health polling gave up")
            return
        }

        transcriptionService.healthCheck { [weak self] health in
            DispatchQueue.main.async {
                guard let self else { return }
                if let health {
                    let wasReady = self.appState.backendReady
                    self.appState.backendReady = true
                    self.appState.modelStatuses = health.models

                    if !wasReady {
                        NSLog("Transcriber backend is up, preparing models for mode %@", self.appState.selectedASRMode)
                        // Бэкенд только что поднялся — просим загрузить модель текущего режима
                        self.transcriptionService.prepareModels(mode: self.appState.selectedASRMode) { prepared in
                            DispatchQueue.main.async {
                                if let prepared { self.appState.modelStatuses = prepared.models }
                            }
                        }
                    }

                    if self.appState.readyForCurrentMode {
                        self.healthPollingActive = false
                        NSLog("Transcriber ready for mode %@", self.appState.selectedASRMode)
                        return
                    }
                } else if self.appState.backendReady {
                    // Бэкенд занят тяжёлым импортом (torch) и не отвечает —
                    // двигаем прогресс локально по серверной оценке времени
                    self.appState.modelStatuses = self.appState.modelStatuses.map { st in
                        guard st.state == "loading" || st.state == "downloading" else { return st }
                        let step = 1.0 / max(st.estimated_sec ?? 30.0, 1.0)
                        return ModelLoadStatus(
                            id: st.id, name: st.name, state: st.state,
                            progress: min(st.progress + step, 0.97),
                            message: st.message, estimated_sec: st.estimated_sec
                        )
                    }
                }

                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    DispatchQueue.main.async {
                        self.pollHealth(remaining: remaining - 1)
                    }
                }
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
        NSLog("Transcriber permissions: microphone=%ld", micStatus.rawValue)
        if micStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }
    }
}

// MARK: - MenuBarDelegate
extension AppDelegate: MenuBarDelegate {
    func menuBarDidToggleRecording() {
        toggleRecording()
    }

    func menuBarDidRequestSettings() {
        SettingsWindowController.show(appState: appState)
    }

    func menuBarDidRequestQuit() {
        NSApplication.shared.terminate(nil)
    }
}
