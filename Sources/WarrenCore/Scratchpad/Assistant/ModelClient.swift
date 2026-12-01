// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum ModelClientError: Error, Equatable, LocalizedError, Sendable {
    case badEndpoint(String)
    case remoteNotAllowed(String)
    case unauthorized
    case http(Int, String)
    case unreachable(String)
    case emptyAnswer

    public var errorDescription: String? {
        switch self {
        case let .badEndpoint(text): "“\(text)” is not an http(s) address."
        case let .remoteNotAllowed(host):
            "\(host) is not on this Mac. Turn on “Allow a server on another machine” to send code there."
        case .unauthorized: "The model server needs an API key (or the key was refused)."
        case let .http(status, message): "The model server answered \(status)\(message.isEmpty ? "" : ": \(message)")."
        case let .unreachable(message): "No model server answered: \(message)"
        case .emptyAnswer: "The model returned nothing."
        }
    }
}

/// One message of a chat request.
public struct ChatMessage: Codable, Equatable, Sendable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }

    public static func system(_ text: String) -> ChatMessage {
        ChatMessage(role: "system", content: text)
    }

    public static func user(_ text: String) -> ChatMessage {
        ChatMessage(role: "user", content: text)
    }
}

/// Talks to a model server with the OpenAI-compatible HTTP API (`/v1/models`, `/v1/completions`,
/// `/v1/chat/completions`), which local servers such as MLX- and llama.cpp-based ones provide. See spec 050.
public struct ModelClient: Sendable {
    public let endpoint: URL
    let apiKey: String?
    let session: URLSession

    /// Checks the address: http(s) only, and on this Mac unless `allowRemote`.
    public init(endpoint text: String, apiKey: String?, allowRemote: Bool, session: URLSession = .shared) throws {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty
        else { throw ModelClientError.badEndpoint(text) }
        guard allowRemote || Self.isLocal(host) else { throw ModelClientError.remoteNotAllowed(host) }
        endpoint = url
        self.apiKey = apiKey?.isEmpty == false ? apiKey : nil
        self.session = session
    }

    /// This Mac: loopback names and addresses, and `.localhost` names.
    public static func isLocal(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return name == "localhost" || name.hasSuffix(".localhost") || name == "::1" || name.hasPrefix("127.")
    }

    // MARK: Requests

    /// The models the server offers.
    public func models() async throws -> [String] {
        let data = try await send(request("models", body: nil), timeout: 5)
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return ((json?["data"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }.sorted()
    }

    /// A chat answer, whole.
    public func chat(
        _ messages: [ChatMessage], model: String, maxTokens: Int, temperature: Double = 0.1, stop: [String] = [],
        timeout: TimeInterval = 30
    ) async throws -> String {
        var body = chatBody(messages, model: model, maxTokens: maxTokens, temperature: temperature, stop: stop)
        body["stream"] = false
        let data = try await send(request("chat/completions", body: body), timeout: timeout)
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choice = (json?["choices"] as? [[String: Any]])?.first
        guard let text = (choice?["message"] as? [String: Any])?["content"] as? String else {
            throw ModelClientError.emptyAnswer
        }
        return text
    }

    /// A raw completion of `prompt`, for fill-in-the-middle prompts.
    public func complete(
        _ prompt: String, model: String, maxTokens: Int, stop: [String] = [], timeout: TimeInterval = 15
    ) async throws -> String {
        var body: [String: Any] = ["model": model, "prompt": prompt, "max_tokens": maxTokens, "temperature": 0.1,
                                   "stream": false]
        if !stop.isEmpty {
            body["stop"] = stop
        }
        let data = try await send(request("completions", body: body), timeout: timeout)
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let text = (json?["choices"] as? [[String: Any]])?.first?["text"] as? String else {
            throw ModelClientError.emptyAnswer
        }
        return text
    }

    /// A chat answer as it is written: each element is the next piece of text. Cancelling the consuming task stops
    /// the request.
    public func streamChat(
        _ messages: [ChatMessage], model: String, maxTokens: Int, temperature: Double = 0.2
    ) -> AsyncThrowingStream<String, Error> {
        var body = chatBody(messages, model: model, maxTokens: maxTokens, temperature: temperature, stop: [])
        body["stream"] = true
        let request = request("chat/completions", body: body)
        let session = session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = request
                    request.timeoutInterval = 120
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var data = Data()
                        for try await byte in bytes.prefix(2000) {
                            data.append(byte)
                        }
                        throw Self.failure(status: http.statusCode, data: data)
                    }
                    for try await line in bytes.lines {
                        guard let piece = Self.streamPiece(line) else { continue }
                        if piece.done {
                            break
                        }
                        if !piece.text.isEmpty {
                            continuation.yield(piece.text)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as ModelClientError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: ModelClientError.unreachable(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Parts

    /// One line of a server-sent events stream: `data: {...}` with `choices[0].delta.content`, or `data: [DONE]`.
    static func streamPiece(_ line: String) -> (text: String, done: Bool)? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            return ("", true)
        }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (json["choices"] as? [[String: Any]])?.first else { return nil }
        let delta = choice["delta"] as? [String: Any]
        let text = (delta?["content"] as? String) ?? (choice["text"] as? String) ?? ""
        return (text, false)
    }

    private func chatBody(
        _ messages: [ChatMessage], model: String, maxTokens: Int, temperature: Double, stop: [String]
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model, "max_tokens": maxTokens, "temperature": temperature,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
        ]
        if !stop.isEmpty {
            body["stop"] = stop
        }
        return body
    }

    func request(_ path: String, body: [String: Any]?) -> URLRequest {
        var request = URLRequest(url: endpoint.appendingPathComponent(path))
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func send(_ request: URLRequest, timeout: TimeInterval) async throws -> Data {
        var request = request
        request.timeoutInterval = timeout
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ModelClientError.unreachable(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Self.failure(status: http.statusCode, data: data)
        }
        return data
    }

    static func failure(status: Int, data: Data) -> ModelClientError {
        if status == 401 || status == 403 {
            return .unauthorized
        }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let message = ((json?["error"] as? [String: Any])?["message"] as? String)
            ?? (json?["detail"] as? String) ?? ""
        return .http(status, String(message.prefix(200)))
    }
}
