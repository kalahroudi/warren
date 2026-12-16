// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import WarrenCore

/// Answers each request from a table and records what was asked.
final class MailpitStub: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [String] = []
    var answers: [String: (Int, String)] = [:]

    var transport: MailpitAPI.Transport {
        { [self] request in
            let method = request.httpMethod ?? "GET"
            let path = request.url!.path + (request.url!.query.map { "?\($0)" } ?? "")
            lock.withLock { requests.append("\(method) \(path)") }
            let key = answers.keys.filter { path.hasPrefix($0) }.max { $0.count < $1.count }
            let (status, body) = key.flatMap { answers[$0] } ?? (404, "File not found")
            return (Data(body.utf8), status)
        }
    }

    static let message = """
    {"ID":"abc123","Subject":"Welcome <b>","From":{"Name":"Shop","Address":"shop@x.test"},
    "To":[{"Name":"","Address":"ana@x.test"}],"Date":"2026-12-16T09:00:00Z","Tags":["shop"],"Username":"shop",
    "Size":10,"Text":"hello","HTML":"<p>hello</p>","Attachments":[],"Inline":[{"PartID":"p1","FileName":"logo.png",
    "ContentType":"image/png","Size":4}]}
    """
}
