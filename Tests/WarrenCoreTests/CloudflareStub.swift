// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import WarrenCore

/// A stand-in for api.cloudflare.com. Each test uses its own token, which keys its routes, so tests running at the
/// same time never see each other's requests.
final class CloudflareStub: URLProtocol, @unchecked Sendable {
    struct Request: @unchecked Sendable {
        let method: String
        let path: String
        let query: String
        let body: [String: Any]?

        var line: String {
            "\(method) \(path)"
        }
    }

    typealias Handler = @Sendable (Request) -> (status: Int, json: String)

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [String: Handler] = [:]
    private nonisolated(unsafe) static var log: [String: [Request]] = [:]

    /// A client whose requests go to `handler`.
    static func api(_ handler: @escaping Handler) -> (CloudflareAPI, token: String) {
        let token = UUID().uuidString
        lock.withLock { handlers[token] = handler }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudflareStub.self]
        return (CloudflareAPI(token: token, session: URLSession(configuration: configuration)), token)
    }

    static func requests(_ token: String) -> [Request] {
        lock.withLock { log[token] ?? [] }
    }

    static func ok(_ result: String) -> (Int, String) {
        (200, #"{"success":true,"errors":[],"result":\#(result)}"#)
    }

    static func failure(_ status: Int, code: Int, _ message: String) -> (Int, String) {
        (status, #"{"success":false,"errors":[{"code":\#(code),"message":"\#(message)"}],"result":null}"#)
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let token = (request.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(
            of: "Bearer ", with: ""
        )
        let url = request.url!
        let path = url.path.replacingOccurrences(of: "/client/v4/", with: "")
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            let count = stream.read(&buffer, maxLength: buffer.count)
            stream.close()
            data = Data(buffer.prefix(max(count, 0)))
        }
        let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let entry = Request(method: request.httpMethod ?? "GET", path: path, query: url.query ?? "", body: body)
        let handler = Self.lock.withLock {
            Self.log[token, default: []].append(entry)
            return Self.handlers[token]
        }
        let (status, json) = handler?(entry) ?? (500, "{}")
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
