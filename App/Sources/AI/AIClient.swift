import Foundation

/// Daily usage returned by GET /v1/quota (and by 429 responses).
struct AIQuota: Equatable {
    var usedTotal: Int
    var usedOpus: Int
    var limitTotal: Int
    var limitOpus: Int

    var fraction: Double { limitTotal > 0 ? min(1, Double(usedTotal) / Double(limitTotal)) : 0 }
    var isExhausted: Bool { limitTotal > 0 && usedTotal >= limitTotal }

    init(usedTotal: Int, usedOpus: Int, limitTotal: Int, limitOpus: Int) {
        self.usedTotal = usedTotal; self.usedOpus = usedOpus
        self.limitTotal = limitTotal; self.limitOpus = limitOpus
    }

    /// Parses `{used:{total,opus}, limits:{total,opus}}`.
    init?(json: Any?) {
        guard let obj = json as? [String: Any],
              let used = obj["used"] as? [String: Any],
              let lim = obj["limits"] as? [String: Any] else { return nil }
        func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
        self.init(usedTotal: int(used["total"]), usedOpus: int(used["opus"]),
                  limitTotal: int(lim["total"]), limitOpus: int(lim["opus"]))
    }
}

enum AIError: Error, Equatable {
    case offline
    case quota(AIQuota?)
    case unauthorized
    case server(String)
    case notConfigured
    /// The user has not allowed sending pages to the AI (see `AIConsent`).
    case consentRequired
}

/// One event of a streamed answer.
enum AIStreamEvent {
    /// Response headers: model tier actually used, whether Opus was downgraded, requests left today.
    case meta(model: String?, downgraded: Bool, remaining: Int?)
    case text(String)
    case stop(reason: String?)
}

/// Talks to the FlowPen worker (`worker/src/index.js`).
final class AIClient {
    static let shared = AIClient()

    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 600
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: cfg, delegate: TestMode.probesRequests ? AIRequestProbe.shared : nil,
                             delegateQueue: nil)
    }

    // MARK: Config

    var baseURL: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "FPAPIBaseURL") as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("$("),
              let url = URL(string: trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed) else { return nil }
        return url
    }

    private var appKey: String {
        (Bundle.main.object(forInfoDictionaryKey: "FPAppKey") as? String) ?? ""
    }

    /// Persistent anonymous device id used for the per-device quota.
    static var deviceID: String {
        let key = "fpDeviceID"
        if let id = UserDefaults.standard.string(forKey: key), !id.isEmpty { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    /// Every request to the server is built here, so nothing leaves the iPad without permission.
    private func request(path: String, method: String) throws -> URLRequest {
        guard AIConsent.isGranted else { throw AIError.consentRequired }
        guard let base = baseURL else { throw AIError.notConfigured }
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = 120
        req.setValue(appKey, forHTTPHeaderField: "x-flowpen-key")
        req.setValue(Self.deviceID, forHTTPHeaderField: "x-device-id")
        return req
    }

    static func mapTransport(_ error: Error) -> Error {
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                 .internationalRoamingOff, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return AIError.offline
            case .cancelled:
                return CancellationError()
            default:
                return AIError.server(e.localizedDescription)
            }
        }
        return error
    }

    // MARK: Quota

    func fetchQuota() async throws -> AIQuota {
        let req = try request(path: "v1/quota", method: "GET")
        do {
            let (data, resp) = try await session.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 { throw AIError.unauthorized }
            guard status == 200, let q = AIQuota(json: try? JSONSerialization.jsonObject(with: data)) else {
                throw AIError.server("quota \(status)")
            }
            return q
        } catch let e as AIError {
            throw e
        } catch {
            throw Self.mapTransport(error)
        }
    }

    // MARK: Ask (streaming)

    /// POST /v1/ask and stream the Anthropic SSE response. Cancel the consuming task to abort.
    func ask(body: [String: Any]) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = try self.request(path: "v1/ask", method: "POST")
                    req.setValue("application/json", forHTTPHeaderField: "content-type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "accept")
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, resp) = try await self.session.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse else { throw AIError.server("no response") }

                    if http.statusCode != 200 {
                        var data = Data()
                        for try await b in bytes {
                            data.append(b)
                            if data.count > 64_000 { break }
                        }
                        throw Self.httpError(status: http.statusCode, body: data)
                    }

                    let model = http.value(forHTTPHeaderField: "x-flowpen-model")
                    let downgraded = http.value(forHTTPHeaderField: "x-flowpen-downgraded") == "1"
                    let remaining = http.value(forHTTPHeaderField: "x-flowpen-remaining").flatMap { Int($0) }
                    continuation.yield(.meta(model: model, downgraded: downgraded, remaining: remaining))

                    var stopReason: String?
                    var sawStop = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard !payload.isEmpty, payload != "[DONE]",
                              let data = payload.data(using: .utf8),
                              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                              let type = obj["type"] as? String else { continue }
                        switch type {
                        case "content_block_delta":
                            if let delta = obj["delta"] as? [String: Any],
                               delta["type"] as? String == "text_delta",
                               let text = delta["text"] as? String {
                                continuation.yield(.text(text))
                            }
                            // thinking_delta / signature_delta / input_json_delta are ignored.
                        case "message_delta":
                            if let delta = obj["delta"] as? [String: Any], let r = delta["stop_reason"] as? String {
                                stopReason = r
                                sawStop = true
                            }
                        case "message_stop":
                            sawStop = true
                        case "error":
                            let err = obj["error"] as? [String: Any]
                            throw AIError.server((err?["type"] as? String) ?? "stream error")
                        default:
                            break
                        }
                    }
                    try Task.checkCancellation()
                    // A byte stream that ends without message_stop / stop_reason was cut off:
                    // report it as a failure so the UI offers Retry and the partial text isn't saved.
                    guard sawStop else { throw AIError.server("stream ended early") }
                    continuation.yield(.stop(reason: stopReason))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.mapTransport(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func httpError(status: Int, body: Data) -> AIError {
        let obj = try? JSONSerialization.jsonObject(with: body)
        switch status {
        case 401: return .unauthorized
        case 429:
            return .quota(AIQuota(json: obj))
        default:
            let detail = ((obj as? [String: Any])?["error"] as? String) ?? "HTTP \(status)"
            return .server(detail)
        }
    }
}
