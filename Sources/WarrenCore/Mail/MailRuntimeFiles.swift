// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The two files Mailpit reads once, while it starts. See `WarrenPaths.mailRuntimeDirectory`.
enum MailRuntimeFiles {
    static func relay(_ paths: WarrenPaths) -> URL {
        paths.mailRuntimeDirectory.appendingPathComponent("relay.yml")
    }

    static func pop3(_ paths: WarrenPaths) -> URL {
        paths.mailRuntimeDirectory.appendingPathComponent("pop3.auth")
    }

    static func remove(_ paths: WarrenPaths) {
        try? FileManager.default.removeItem(at: paths.mailRuntimeDirectory)
    }

    /// Writes a file only the user can read, in a folder only the user can open.
    static func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try Data(text.utf8).write(to: file)
    }

    private static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''").replacingOccurrences(of: "\n", with: " ") + "'"
    }

    /// Mailpit's relay configuration (YAML).
    static func relayYAML(_ relay: MailRelay, password: String?) -> String {
        var lines = [
            "# Written by Warren for one start of Mailpit, then removed.",
            "host: \(quoted(relay.host))",
            "port: \(relay.port)",
            "starttls: \(relay.security == .startTLS)",
            "tls: \(relay.security == .tls)",
        ]
        if let username = relay.username {
            lines.append("auth: plain")
            lines.append("username: \(quoted(username))")
            lines.append("password: \(quoted(password ?? ""))")
        } else {
            lines.append("auth: none")
        }
        if let allowed = relay.allowedRecipients {
            lines.append("allowed-recipients: \(quoted(allowed))")
        }
        if let prefix = relay.subjectPrefix, !prefix.isEmpty {
            lines.append("subject-prefix: \(quoted(prefix))")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

extension ServiceManager {
    /// Before Mailpit starts: writes the login files it reads, and starts spam scoring when it is on. A spam service
    /// that cannot start never stops mail from being caught; the checks just report it is off.
    func prepareMailpit(_: InstalledService, onProgress: @Sendable (String) -> Void) async throws {
        MailRuntimeFiles.remove(paths)
        var settings = MailSettings.load(paths)
        if var pop3 = settings.pop3 {
            if !isFree(pop3.port) {
                pop3.port = try MailTesting.freePort(
                    MailSettings.pop3PortChoices,
                    avoiding: takenPorts(),
                    isFree: isFree
                )
                settings.pop3 = pop3
                try settings.save(paths)
            }
            guard let password = mailSecrets.pop3Password.read() else { throw MailError.noPOP3 }
            try MailRuntimeFiles.write("\(pop3.username):\(password)\n", to: MailRuntimeFiles.pop3(paths))
        }
        if let relay = settings.relay {
            let password = mailSecrets.relayPassword.read()
            if relay.username != nil, password == nil {
                throw MailError.relayPasswordMissing
            }
            try MailRuntimeFiles.write(
                MailRuntimeFiles.relayYAML(relay, password: password), to: MailRuntimeFiles.relay(paths)
            )
        }
        if settings.spam, let spam = store.list().first(where: { $0.kind == .spam }) {
            do {
                try await start(spam.id, onProgress: onProgress)
            } catch {
                onProgress("Spam scoring could not start: \(error.localizedDescription)")
            }
        }
    }
}
