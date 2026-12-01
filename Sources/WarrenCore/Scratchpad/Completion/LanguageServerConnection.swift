// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum LanguageServerError: Error, Equatable, LocalizedError, Sendable {
    case failedToStart(String)
    case exited(String)
    case timedOut(String)
    case responseError(String)

    public var errorDescription: String? {
        switch self {
        case let .failedToStart(message): "The language server did not start: \(message)"
        case let .exited(message): "The language server stopped\(message.isEmpty ? "" : ": \(message)")"
        case let .timedOut(method): "The language server did not answer \(method) in time."
        case let .responseError(message): "The language server returned an error: \(message)"
        }
    }
}

/// A language server process spoken to over standard input and output with JSON-RPC in Content-Length frames, the
/// transport the Language Server Protocol uses. Requests from the server get an empty answer; notifications from it
/// are ignored. See spec 049.
public final class LanguageServerConnection: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<Data, Error>] = [:]
    private var stderrTail: [String] = []
    private var finished = false
    /// Messages the server shows the user (`window/showMessage`, `window/logMessage` is ignored), such as progress.
    public var onShowMessage: (@Sendable (String) -> Void)? {
        get { lock.withLock { showMessage } }
        set { lock.withLock { showMessage = newValue } }
    }

    private var showMessage: (@Sendable (String) -> Void)?

    public init(command: [String], directory: URL, environment: [String: String]) throws {
        guard let executable = command.first else { throw LanguageServerError.failedToStart("no command") }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(command.dropFirst())
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // Writing to a server that just exited must fail the request, not end Warren.
        signal(SIGPIPE, SIG_IGN)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self?.received(data)
            }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self?.receivedError(data)
            }
        }
        process.terminationHandler = { [weak self] _ in self?.terminated() }
        do {
            try process.run()
        } catch {
            throw LanguageServerError.failedToStart(error.localizedDescription)
        }
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lock.withLock { !finished } && process.isRunning
    }

    /// Sends a request and returns its `result` as JSON. Cancelling the task, or no answer within `timeout`, throws.
    public func request(_ method: String, params: Data, timeout: TimeInterval = 5) async throws -> Data {
        let id = lock.withLock {
            defer { nextID += 1 }
            return nextID
        }
        let message = Self.message(id: id, method: method, params: params)
        // A dispatch timer rather than a task: it fires on time even when the task pool is busy.
        let timer = DispatchWorkItem { [weak self] in
            self?.fail(id, with: LanguageServerError.timedOut(method))
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let alive = lock.withLock {
                    guard !finished else { return false }
                    waiting[id] = continuation
                    return true
                }
                guard alive else {
                    continuation.resume(throwing: LanguageServerError.exited(lastError))
                    return
                }
                write(message)
            }
        } onCancel: { [weak self] in
            self?.fail(id, with: CancellationError())
        }
    }

    public func notify(_ method: String, params: Data) {
        write(Self.message(id: nil, method: method, params: params))
    }

    /// Ends the server. Pending requests fail.
    public func stop() {
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        if process.isRunning {
            process.terminate()
        }
        terminated()
    }

    // MARK: Framing

    static func message(id: Int?, method: String, params: Data) -> Data {
        var body = Data(#"{"jsonrpc":"2.0","#.utf8)
        if let id {
            body.append(Data(#""id":\#(id),"#.utf8))
        }
        body.append(Data(#""method":"#.utf8))
        body.append(JSON.encode(method))
        body.append(Data(#","params":"#.utf8))
        body.append(params)
        body.append(Data("}".utf8))
        return frame(body)
    }

    static func frame(_ body: Data) -> Data {
        Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body
    }

    /// Takes every complete message off the front of `buffer`.
    static func messages(from buffer: inout Data) -> [Data] {
        var found: [Data] = []
        let separator = Data("\r\n\r\n".utf8)
        while let end = buffer.range(of: separator) {
            let header = String(bytes: buffer[buffer.startIndex ..< end.lowerBound], encoding: .utf8) ?? ""
            let length = header.split(separator: "\r\n").compactMap { line -> Int? in
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }.first
            guard let length else {
                // Not a header we understand: drop it and look for the next one.
                buffer.removeSubrange(buffer.startIndex ..< end.upperBound)
                continue
            }
            guard buffer.distance(from: end.upperBound, to: buffer.endIndex) >= length else { break }
            let bodyEnd = buffer.index(end.upperBound, offsetBy: length)
            found.append(Data(buffer[end.upperBound ..< bodyEnd]))
            buffer.removeSubrange(buffer.startIndex ..< bodyEnd)
        }
        return found
    }

    private func write(_ data: Data) {
        do {
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch {
            terminated()
        }
    }

    private func received(_ data: Data) {
        let messages = lock.withLock {
            buffer.append(data)
            return Self.messages(from: &buffer)
        }
        messages.forEach(handle)
    }

    private func receivedError(_ data: Data) {
        let lines = (String(bytes: data, encoding: .utf8) ?? "").split(whereSeparator: \.isNewline).map(String.init)
        lock.withLock {
            stderrTail = Array((stderrTail + lines).suffix(20))
        }
    }

    private var lastError: String {
        lock.withLock {
            stderrTail.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        }
    }

    private func handle(_ message: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else { return }
        let method = object["method"] as? String
        if let method {
            if method == "window/showMessage",
               let text = (object["params"] as? [String: Any])?["message"] as? String
            {
                lock.withLock { showMessage }?(text)
            }
            // A request from the server: answer so it does not wait. Configuration asks for one value per item.
            guard let id = object["id"] else { return }
            var result: Any = NSNull()
            if method == "workspace/configuration",
               let items = (object["params"] as? [String: Any])?["items"] as? [Any]
            {
                result = Array(repeating: NSNull(), count: items.count)
            }
            let reply: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
            if let body = try? JSONSerialization.data(withJSONObject: reply) {
                write(Self.frame(body))
            }
            return
        }
        guard let id = (object["id"] as? NSNumber)?.intValue else { return }
        let continuation = lock.withLock { waiting.removeValue(forKey: id) }
        if let error = object["error"] as? [String: Any] {
            continuation?.resume(throwing: LanguageServerError.responseError(error["message"] as? String ?? "unknown"))
            return
        }
        let result = object["result"] ?? NSNull()
        let data = (try? JSONSerialization.data(withJSONObject: result, options: .fragmentsAllowed)) ??
            Data("null".utf8)
        continuation?.resume(returning: data)
    }

    private func fail(_ id: Int, with error: Error) {
        lock.withLock { waiting.removeValue(forKey: id) }?.resume(throwing: error)
    }

    private func terminated() {
        let pending = lock.withLock {
            finished = true
            defer { waiting = [:] }
            return waiting
        }
        let error = LanguageServerError.exited(lastError)
        pending.values.forEach { $0.resume(throwing: error) }
    }
}

/// Small helpers for building request parameters as JSON.
enum JSON {
    static func encode(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
            ?? Data("null".utf8)
    }
}
