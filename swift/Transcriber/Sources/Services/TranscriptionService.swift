import Foundation

/// HTTP-клиент для связи с Python-бэкендом
class TranscriptionService {
    private let appState: AppState
    private let baseURL: String

    init(appState: AppState, port: Int = 19876) {
        self.appState = appState
        self.baseURL = "http://127.0.0.1:\(port)"
    }

    // MARK: - Health Check

    func healthCheck(completion: @escaping (BackendHealthResponse?) -> Void) {
        guard let url = URL(string: "\(baseURL)/health") else {
            completion(nil)
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 3

        URLSession.shared.dataTask(with: request) { data, response, error in
            guard error == nil,
                  let data,
                  let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200,
                  let health = try? JSONDecoder().decode(BackendHealthResponse.self, from: data) else {
                completion(nil)
                return
            }

            completion(health)
        }.resume()
    }

    // MARK: - Подготовка моделей под режим ASR

    /// Просит бэкенд загрузить модели для режима (фоново). Ответ — текущий статус.
    func prepareModels(mode: String, completion: ((BackendHealthResponse?) -> Void)? = nil) {
        guard let url = URL(string: "\(baseURL)/models/prepare") else {
            completion?(nil)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10
        request.httpBody = "asr_mode=\(mode)".data(using: .utf8)

        URLSession.shared.dataTask(with: request) { data, response, error in
            guard error == nil,
                  let data,
                  let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200,
                  let health = try? JSONDecoder().decode(BackendHealthResponse.self, from: data) else {
                completion?(nil)
                return
            }
            completion?(health)
        }.resume()
    }

    // MARK: - Transcription

    func transcribe(audioURL: URL, completion: @escaping (Result<TranscriptionResult, Error>) -> Void) {
        guard let url = URL(string: "\(baseURL)/transcribe") else {
            completion(.failure(TranscriptionError.invalidURL))
            return
        }

        // Создаём multipart form data
        let boundary = UUID().uuidString
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300 // 5 минут для длинных записей

        guard let audioData = try? Data(contentsOf: audioURL) else {
            completion(.failure(TranscriptionError.fileReadError))
            return
        }

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n".data(using: .utf8)!)
        appendMultipartField(name: "asr_mode", value: appState.selectedASRMode, boundary: boundary, body: &body)
        appendMultipartField(name: "openai_api_key", value: appState.openAIAPIKey, boundary: boundary, body: &body)
        appendMultipartField(name: "local_cleanup_enabled", value: appState.localCleanupEnabled ? "true" : "false", boundary: boundary, body: &body)
        appendMultipartField(name: "local_filler_words", value: appState.localFillerWords, boundary: boundary, body: &body)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }

            guard let data = data else {
                completion(.failure(TranscriptionError.noData))
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                completion(.failure(TranscriptionError.invalidResponse))
                return
            }

            if httpResponse.statusCode == 200 {
                do {
                    let result = try JSONDecoder().decode(TranscriptionResponse.self, from: data)
                    completion(.success(TranscriptionResult(
                        text: result.text,
                        tokensInput: result.tokens_input,
                        tokensOutput: result.tokens_output,
                        tokensTotal: result.tokens_total,
                        tokensInputAudio: result.tokens_input_audio,
                        tokensInputText: result.tokens_input_text
                    )))
                } catch {
                    completion(.failure(error))
                }
            } else {
                // Парсим ошибку от сервера
                if let errorJson = try? JSONDecoder().decode(ErrorDetail.self, from: data) {
                    completion(.failure(TranscriptionError.serverError(errorJson.detail)))
                } else {
                    completion(.failure(TranscriptionError.serverError("HTTP \(httpResponse.statusCode)")))
                }
            }
        }.resume()
    }

    private func appendMultipartField(name: String, value: String, boundary: String, body: inout Data) {
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
        body.append(value.data(using: .utf8) ?? Data())
        body.append("\r\n".data(using: .utf8)!)
    }

    // MARK: - Model Management

    func activateModel(modelID: String, completion: @escaping (Bool) -> Void) {
        guard let url = URL(string: "\(baseURL)/models/\(modelID)/activate") else {
            completion(false)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120 // Может занять время для скачивания + загрузки

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                completion(true)
            } else {
                completion(false)
            }
        }.resume()
    }

    func listModels(completion: @escaping ([BackendModelInfo]) -> Void) {
        guard let url = URL(string: "\(baseURL)/models") else {
            completion([])
            return
        }

        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data = data,
                  let models = try? JSONDecoder().decode([BackendModelInfo].self, from: data) else {
                completion([])
                return
            }
            completion(models)
        }.resume()
    }
}

// MARK: - Models

struct TranscriptionResponse: Codable {
    let text: String
    let duration_ms: Int
    let audio_duration_sec: Double
    let asr_mode: String
    let tokens_input: Int?
    let tokens_output: Int?
    let tokens_total: Int?
    let tokens_input_audio: Int?
    let tokens_input_text: Int?
}

struct TranscriptionResult {
    let text: String
    let tokensInput: Int?
    let tokensOutput: Int?
    let tokensTotal: Int?
    let tokensInputAudio: Int?
    let tokensInputText: Int?
}

struct BackendModelInfo: Codable, Identifiable {
    let id: String
    let name: String
    let description: String
    let has_builtin_punctuation: Bool
    let approximate_size_mb: Int
    let is_downloaded: Bool
    let is_loaded: Bool
    let is_active: Bool
}

struct ErrorDetail: Codable {
    let detail: String
}

struct BackendHealthResponse: Codable {
    let status: String
    let model_loaded: Bool
    let preparing_mode: String?
    let models: [ModelLoadStatus]
}

enum TranscriptionError: LocalizedError {
    case invalidURL
    case fileReadError
    case noData
    case invalidResponse
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Неверный URL бэкенда"
        case .fileReadError: return "Не удалось прочитать аудиофайл"
        case .noData: return "Пустой ответ от сервера"
        case .invalidResponse: return "Некорректный ответ сервера"
        case .serverError(let msg): return msg
        }
    }
}
