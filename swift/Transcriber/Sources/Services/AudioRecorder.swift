import AVFoundation
import Combine

/// Записывает аудио с микрофона в WAV 16kHz mono.
/// Использует ручную запись WAV вместо AVAudioFile, чтобы обойти
/// краш в AudioFileFormatRegistry на macOS 26.x (memory corruption).
class AudioRecorder: NSObject {
    enum AudioRecorderError: LocalizedError {
        case emptyRecording
        case inputDeviceUnavailable
        case inputDeviceSwitchFailed(OSStatus)

        var errorDescription: String? {
            switch self {
            case .emptyRecording:
                return "Не удалось записать звук. Проверьте выбранный микрофон и уровень сигнала."
            case .inputDeviceUnavailable:
                return "Выбранный микрофон недоступен. Выберите другой источник входа."
            case .inputDeviceSwitchFailed(let status):
                return "Не удалось переключить источник входа (CoreAudio status: \(status))."
            }
        }
    }

    private let appState: AppState
    private var audioEngine: AVAudioEngine?
    private var outputFileHandle: FileHandle?
    private var outputURL: URL?
    private var timer: Timer?
    private var maxDurationCallback: (() -> Void)?
    private let fileWriteQueue = DispatchQueue(label: "Transcriber.AudioRecorder.FileWriteQueue")
    private var recordedFrameCount: AVAudioFramePosition = 0
    private var previousDefaultInputDeviceID: AudioDeviceID?
    private var shouldRestoreDefaultInputDevice = false

    // WAV params
    private let wavSampleRate: UInt32 = 16000
    private let wavChannels: UInt16 = 1
    private let wavBitsPerSample: UInt16 = 16  // Int16 PCM для совместимости

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    // MARK: - WAV file helpers

    /// Записывает 44-байтный WAV-заголовок (dataSize = 0, обновим потом)
    private func writeWAVHeader(to handle: FileHandle) {
        var header = Data(count: 44)
        let byteRate = wavSampleRate * UInt32(wavChannels) * UInt32(wavBitsPerSample / 8)
        let blockAlign = wavChannels * (wavBitsPerSample / 8)

        header.withUnsafeMutableBytes { ptr in
            // "RIFF"
            ptr.storeBytes(of: UInt32(0x46464952), toByteOffset: 0, as: UInt32.self)  // "RIFF" little-endian
            // file size placeholder (will update later)
            ptr.storeBytes(of: UInt32(36).littleEndian, toByteOffset: 4, as: UInt32.self)
            // "WAVE"
            ptr.storeBytes(of: UInt32(0x45564157), toByteOffset: 8, as: UInt32.self)
            // "fmt "
            ptr.storeBytes(of: UInt32(0x20746d66), toByteOffset: 12, as: UInt32.self)
            // fmt chunk size = 16
            ptr.storeBytes(of: UInt32(16).littleEndian, toByteOffset: 16, as: UInt32.self)
            // PCM format = 1
            ptr.storeBytes(of: UInt16(1).littleEndian, toByteOffset: 20, as: UInt16.self)
            // channels
            ptr.storeBytes(of: wavChannels.littleEndian, toByteOffset: 22, as: UInt16.self)
            // sample rate
            ptr.storeBytes(of: wavSampleRate.littleEndian, toByteOffset: 24, as: UInt32.self)
            // byte rate
            ptr.storeBytes(of: byteRate.littleEndian, toByteOffset: 28, as: UInt32.self)
            // block align
            ptr.storeBytes(of: blockAlign.littleEndian, toByteOffset: 32, as: UInt16.self)
            // bits per sample
            ptr.storeBytes(of: wavBitsPerSample.littleEndian, toByteOffset: 34, as: UInt16.self)
            // "data"
            ptr.storeBytes(of: UInt32(0x61746164), toByteOffset: 36, as: UInt32.self)
            // data size placeholder
            ptr.storeBytes(of: UInt32(0).littleEndian, toByteOffset: 40, as: UInt32.self)
        }

        handle.write(header)
    }

    /// Обновляет размеры в WAV-заголовке после завершения записи
    private func finalizeWAVHeader(at url: URL, dataSize: UInt32) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }

        // RIFF chunk size = dataSize + 36
        handle.seek(toFileOffset: 4)
        var riffSize = (dataSize + 36).littleEndian
        handle.write(Data(bytes: &riffSize, count: 4))

        // data chunk size
        handle.seek(toFileOffset: 40)
        var ds = dataSize.littleEndian
        handle.write(Data(bytes: &ds, count: 4))
    }

    /// Конвертирует Float32 буфер в Int16 PCM Data
    private func float32ToInt16Data(buffer: AVAudioPCMBuffer) -> Data {
        guard let floatData = buffer.floatChannelData else { return Data() }
        let frameCount = Int(buffer.frameLength)
        var int16Data = Data(count: frameCount * 2)

        int16Data.withUnsafeMutableBytes { rawPtr in
            let int16Ptr = rawPtr.bindMemory(to: Int16.self)
            let floatPtr = floatData.pointee
            for i in 0..<frameCount {
                let sample = max(-1.0, min(1.0, floatPtr[i]))
                int16Ptr[i] = Int16(sample * 32767.0)
            }
        }

        return int16Data
    }

    // MARK: - Device enumeration

    /// Возвращает список доступных аудиоустройств ввода.
    /// id — это UID устройства (kAudioDevicePropertyDeviceUID): в отличие от
    /// числового AudioDeviceID он не меняется после перезагрузки системы.
    static func availableInputDevices() -> [(id: String, name: String)] {
        var devices: [(id: String, name: String)] = []
        devices.append((id: "default", name: "Системный (по умолчанию)"))
        for device in inputDevicesWithIDs() {
            devices.append((id: device.uid, name: device.name))
        }
        return devices
    }

    /// Перечисляет устройства ввода: (CoreAudio ID, стабильный UID, имя)
    private static func inputDevicesWithIDs() -> [(deviceID: AudioDeviceID, uid: String, name: String)] {
        var result: [(deviceID: AudioDeviceID, uid: String, name: String)] = []

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress, 0, nil, &dataSize
        )
        guard status == noErr else { return result }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)

        AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress, 0, nil, &dataSize, &deviceIDs
        )

        for deviceID in deviceIDs {
            var inputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )

            var inputSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(deviceID, &inputAddress, 0, nil, &inputSize) == noErr else { continue }

            let bufferListPointer = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: 1)
            defer { bufferListPointer.deallocate() }

            guard AudioObjectGetPropertyData(deviceID, &inputAddress, 0, nil, &inputSize, bufferListPointer) == noErr else { continue }

            let bufferList = UnsafeMutableAudioBufferListPointer(bufferListPointer)
            let hasInput = bufferList.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
            guard hasInput else { continue }

            // Имя устройства
            var nameAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceNameCFString,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfName: CFString = "" as CFString
            var nameSize = UInt32(MemoryLayout<CFString>.size)
            let nameStatus = AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &nameSize, &cfName)
            let deviceName = nameStatus == noErr ? (cfName as String) : "Unknown Device"

            // Стабильный UID
            var uidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfUID: CFString = "" as CFString
            var uidSize = UInt32(MemoryLayout<CFString>.size)
            guard AudioObjectGetPropertyData(deviceID, &uidAddress, 0, nil, &uidSize, &cfUID) == noErr else { continue }

            result.append((deviceID: deviceID, uid: cfUID as String, name: deviceName))
        }

        return result
    }

    // MARK: - Recording

    /// Начинает запись
    func startRecording(deviceID: String?, maxDuration: TimeInterval, onMaxDuration: @escaping () -> Void) throws {
        self.maxDurationCallback = onMaxDuration
        self.recordedFrameCount = 0
        self.outputFileHandle = nil
        self.outputURL = nil

        // Создаём временный файл
        let tempDir = FileManager.default.temporaryDirectory
        let fileName = "transcriber_\(Int(Date().timeIntervalSince1970)).wav"
        let url = tempDir.appendingPathComponent(fileName)
        outputURL = url

        // Настраиваем audio engine
        audioEngine = AVAudioEngine()
        guard let engine = audioEngine else {
            throw AudioRecorderError.emptyRecording
        }

        let inputNode = engine.inputNode

        do {
            try configureInputDeviceIfNeeded(deviceID: deviceID)
        } catch {
            cleanupFailedRecording()
            restoreDefaultInputDeviceIfNeeded()
            throw error
        }

        // Формат записи: 16kHz, mono, Float32 (для конвертера)
        let recordingFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(wavSampleRate),
            channels: AVAudioChannelCount(wavChannels),
            interleaved: false
        )!

        // Получаем формат входного узла.
        // ВАЖНО: используем только реальный формат от железа.
        // Нельзя подставлять фолбэк — installTap и AudioUnit крашатся
        // если формат не совпадает с реальным устройством.
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            cleanupFailedRecording()
            restoreDefaultInputDeviceIfNeeded()
            throw NSError(
                domain: "Transcriber.AudioRecorder",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "Микрофон недоступен (sampleRate=0). Проверьте System Settings → Sound → Input."]
            )
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: recordingFormat) else {
            cleanupFailedRecording()
            restoreDefaultInputDeviceIfNeeded()
            throw NSError(
                domain: "Transcriber.AudioRecorder",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Не удалось создать аудио конвертер (input: \(inputFormat.sampleRate)Hz, \(inputFormat.channelCount)ch)."]
            )
        }

        // Создаём WAV-файл вручную (без AVAudioFile — обходим краш AudioFileFormatRegistry)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let fileHandle = try? FileHandle(forWritingTo: url) else {
            cleanupFailedRecording()
            restoreDefaultInputDeviceIfNeeded()
            throw NSError(
                domain: "Transcriber.AudioRecorder",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Не удалось создать файл записи."]
            )
        }
        writeWAVHeader(to: fileHandle)
        outputFileHandle = fileHandle

        // Устанавливаем tap
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, time in
            guard let self = self else { return }

            let frameCount = AVAudioFrameCount(
                Double(buffer.frameLength) * recordingFormat.sampleRate / inputFormat.sampleRate
            )
            guard let convertedBuffer = AVAudioPCMBuffer(
                pcmFormat: recordingFormat,
                frameCapacity: frameCount
            ) else { return }

            var error: NSError?
            let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }

            let convStatus = converter.convert(to: convertedBuffer, error: &error, withInputFrom: inputBlock)
            guard error == nil else {
                print("Ошибка конвертации аудио: \(error!.localizedDescription)")
                return
            }

            guard convStatus == .haveData || convStatus == .inputRanDry,
                  convertedBuffer.frameLength > 0 else {
                return
            }

            // Конвертируем Float32 → Int16 и пишем в файл
            let pcmData = self.float32ToInt16Data(buffer: convertedBuffer)

            self.fileWriteQueue.async { [weak self] in
                guard let self = self, let fh = self.outputFileHandle else { return }
                fh.write(pcmData)
                self.recordedFrameCount += AVAudioFramePosition(convertedBuffer.frameLength)
            }

            // Обновляем уровень звука
            let level = self.calculateLevel(buffer: buffer)
            DispatchQueue.main.async {
                self.appState.audioLevel = level
            }
        }

        // Запускаем engine
        do {
            try engine.start()
        } catch {
            cleanupFailedRecording()
            restoreDefaultInputDeviceIfNeeded()
            throw error
        }

        // Таймер длительности
        DispatchQueue.main.async {
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.appState.recordingDuration += 0.1
                if self.appState.recordingDuration >= maxDuration {
                    self.maxDurationCallback?()
                }
            }
        }
    }

    /// Останавливает запись
    func stopRecording(completion: @escaping (URL?) -> Void) {
        timer?.invalidate()
        timer = nil

        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil

        // Ждём завершения всех операций записи
        fileWriteQueue.sync {}

        // Финализируем WAV-заголовок
        if let fh = outputFileHandle {
            let dataSize = UInt32(recordedFrameCount) * UInt32(wavChannels) * UInt32(wavBitsPerSample / 8)
            try? fh.close()
            if let url = outputURL {
                finalizeWAVHeader(at: url, dataSize: dataSize)
            }
        }
        outputFileHandle = nil
        restoreDefaultInputDeviceIfNeeded()

        DispatchQueue.main.async {
            self.appState.audioLevel = 0
        }

        guard let outputURL = outputURL else {
            completion(nil)
            return
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?
            .intValue ?? 0

        guard recordedFrameCount > 0, fileSize > 44 else {
            completion(nil)
            return
        }

        completion(outputURL)
    }

    // MARK: - Level metering

    private func calculateLevel(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0 }

        let channelDataValue = channelData.pointee
        let channelDataValueArray = stride(from: 0, to: Int(buffer.frameLength), by: buffer.stride).map {
            channelDataValue[$0]
        }

        let rms = sqrt(channelDataValueArray.map { $0 * $0 }.reduce(0, +) / Float(buffer.frameLength))

        let avgPower = 20 * log10(max(rms, 0.000001))
        let minDb: Float = -60
        let maxDb: Float = 0
        let normalized = max(0, min(1, (avgPower - minDb) / (maxDb - minDb)))

        return normalized
    }

    // MARK: - Input device management

    private func configureInputDeviceIfNeeded(deviceID: String?) throws {
        shouldRestoreDefaultInputDevice = false
        previousDefaultInputDeviceID = nil

        guard let deviceID, deviceID != "default" else { return }

        guard let targetDeviceID = Self.resolveDeviceID(from: deviceID) else {
            print("AudioRecorder: устройство '\(deviceID)' недоступно — используется системный микрофон по умолчанию.")
            return
        }

        let currentDefault = try Self.currentDefaultInputDeviceID()
        previousDefaultInputDeviceID = currentDefault

        guard currentDefault != targetDeviceID else { return }

        let status = Self.setDefaultInputDevice(targetDeviceID)
        guard status == noErr else {
            throw AudioRecorderError.inputDeviceSwitchFailed(status)
        }

        shouldRestoreDefaultInputDevice = true
    }

    private func restoreDefaultInputDeviceIfNeeded() {
        defer {
            shouldRestoreDefaultInputDevice = false
            previousDefaultInputDeviceID = nil
        }

        guard shouldRestoreDefaultInputDevice,
              let previousDefaultInputDeviceID else { return }

        let status = Self.setDefaultInputDevice(previousDefaultInputDeviceID)
        if status != noErr {
            print("Не удалось восстановить системный микрофон: \(status)")
        }
    }

    /// Находит текущий AudioDeviceID по сохранённому UID устройства
    private static func resolveDeviceID(from uid: String) -> AudioDeviceID? {
        inputDevicesWithIDs().first(where: { $0.uid == uid })?.deviceID
    }

    private static func currentDefaultInputDeviceID() throws -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceID
        )
        guard status == noErr else {
            throw AudioRecorderError.inputDeviceSwitchFailed(status)
        }
        return deviceID
    }

    @discardableResult
    private static func setDefaultInputDevice(_ deviceID: AudioDeviceID) -> OSStatus {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableDeviceID = deviceID
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size), &mutableDeviceID
        )
    }

    private func cleanupFailedRecording() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil

        if let fh = outputFileHandle {
            try? fh.close()
        }
        outputFileHandle = nil

        if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        outputURL = nil
        recordedFrameCount = 0
    }
}
