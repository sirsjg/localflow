import Foundation

/// Small helpers shared by the speech and cleanup services.
enum HTTP {
    /// Sends the request and returns the JSON object in the response. Throws the service's own
    /// error message on a non-200 status; `service` names it ("Claude", "Ollama", ...).
    static func json(_ request: URLRequest, body: Data, service: String) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            // Errors come as {"error": "..."} (Ollama, whisper.cpp) or {"error": {"message": "..."}}.
            let message = (json["error"] as? [String: Any])?["message"] as? String ?? json["error"] as? String
                ?? String(data: data.prefix(200), encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 } ?? "no response"
            throw error("\(service): \(message) (HTTP \(status))")
        }
        return json
    }

    /// A POST request to `base` + `path`. Throws when the configured base URL isn't a valid one.
    static func post(_ base: String, _ path: String, timeout: TimeInterval, bearer: String? = nil) throws -> URLRequest {
        guard let url = URL(string: base), url.scheme?.hasPrefix("http") == true, url.host != nil else {
            throw error("\"\(base)\" is not a valid URL; check your config")
        }
        var request = URLRequest(url: url.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "authorization") }
        return request
    }

    /// Encodes a WAV file and text fields as multipart/form-data, and sets the request's content type.
    static func multipart(wav: Data, fields: [(String, String)], into request: inout URLRequest) -> Data {
        let boundary = "LocalFlow-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "content-type")
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n".utf8))
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    /// The host part of a base URL, for showing which service is in use.
    static func host(_ base: String) -> String { URL(string: base)?.host ?? base }

    static func error(_ message: String) -> NSError {
        NSError(domain: "LocalFlow", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
