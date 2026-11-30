// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import WarrenCore

let shareUsage = """
usage: warren share status [<site>] [--json]
       warren share quick <site> [--yes]
       warren share domain <site> --host <name> [--access-email <address>]... [--access-domain <domain>]... [--yes]
       warren share stop <site>
       warren share cloudflare connect [--account <id or name>]
       warren share cloudflare status
       warren share cloudflare disconnect

  quick   a random https link on trycloudflare.com, no account needed
  domain  a name on a domain in your Cloudflare account; with --access-* only those people can open it
  connect reads an API token from standard input (or asks for it) and keeps it in the Keychain.
          Create one at: \(CloudflareAPI.createTokenURL.absoluteString)
          Permissions: \(CloudflareAPI.requiredPermissions.joined(separator: "; "))
"""

private struct ShareStatusLine: Encodable {
    let id: String
    let kind: String?
    let status: String
    let url: String?
    let detail: String?
    let port: Int?
    let accessEmails: [String]?
    let accessDomains: [String]?
}

func runShare(_ arguments: [String], paths: WarrenPaths) async throws {
    let options = ShareOptions(arguments)
    let sharing = SiteSharing(paths: paths)
    switch (options.positional.first, options.positional.dropFirst().first) {
    case let ("status", id):
        try printShareStatus(id, json: options.flags.contains("--json"), sharing: sharing, paths: paths)
    case let ("quick", id?):
        let site = try SiteRegistry(paths: paths).show(id: id)
        try confirmPublic("Anyone with the link will be able to open \(site.domains.first ?? id).", options)
        print("sharing \(id) through a Cloudflare quick tunnel…")
        let record = try await sharing.share(site, ShareRequest(kind: .cloudflareQuick))
        print("live at \(record.url ?? "?")")
    case let ("domain", id?):
        try await shareOnDomain(id, options: options, sharing: sharing, paths: paths)
    case let ("stop", id?):
        guard sharing.record(for: id) != nil else { throw ShareError.notShared(id) }
        try await sharing.stop(id)
        print("stopped sharing \(id)")
    case let ("cloudflare", verb?):
        try await runCloudflare(verb, options: options, sharing: sharing, paths: paths)
    default:
        throw CLIError(shareUsage)
    }
}

private struct ShareOptions {
    var positional: [String] = []
    var flags: Set<String> = []
    var values: [String: [String]] = [:]

    init(_ arguments: [String]) {
        let valued: Set = ["--host", "--access-email", "--access-domain", "--account"]
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            if valued.contains(word), index + 1 < arguments.count {
                values[word, default: []].append(arguments[index + 1])
                index += 2
                continue
            }
            if word.hasPrefix("-") {
                flags.insert(word)
            } else {
                positional.append(word)
            }
            index += 1
        }
    }
}

private func confirmPublic(_ who: String, _ options: ShareOptions) throws {
    guard !options.flags.contains("--yes") else { return }
    guard confirm("\(who) It goes through to the site on this Mac. Share it?") else {
        throw CLIError("not shared")
    }
}

private func shareOnDomain(_ id: String, options: ShareOptions, sharing: SiteSharing, paths: WarrenPaths) async throws {
    guard let host = options.values["--host"]?.last?.lowercased() else { throw CLIError(shareUsage) }
    let site = try SiteRegistry(paths: paths).show(id: id)
    let zones = try await CloudflareConnection(paths: paths).zones()
    guard let zone = zones.filter({ host == $0.name || host.hasSuffix("." + $0.name) })
        .max(by: { $0.name.count < $1.name.count })
    else {
        throw CLIError(
            "\(host) is not in any domain of the connected account (\(zones.map(\.name).joined(separator: ", ")))"
        )
    }
    let access = ShareAccess(
        emails: options.values["--access-email"] ?? [],
        emailDomains: (options.values["--access-domain"] ?? []).map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }
    )
    let who = access.isOpen ? "Anyone who knows https://\(host) will be able to open it."
        : "Only \(access.text) will be able to open https://\(host), after signing in with Cloudflare Access."
    try confirmPublic(who, options)
    print("sharing \(id) on \(host)…")
    let record = try await sharing.share(
        site, ShareRequest(kind: .cloudflareDomain, hostname: host, zoneID: zone.id, access: access)
    )
    print("live at \(record.url ?? "?")" + (access.isOpen ? "" : " (Cloudflare Access: \(access.text))"))
}

private func runCloudflare(
    _ verb: String,
    options: ShareOptions,
    sharing: SiteSharing,
    paths: WarrenPaths
) async throws {
    let connection = CloudflareConnection(paths: paths)
    switch verb {
    case "connect":
        let token = try readToken()
        let accounts = try await connection.accounts(token: token)
        let wanted = options.values["--account"]?.last
        let account: CloudflareAccountInfo
        if let wanted {
            guard let match = accounts.first(where: { $0.id == wanted || $0.name == wanted }) else {
                throw CLIError("no account '\(wanted)'. The token can use: " + accountList(accounts))
            }
            account = match
        } else if accounts.count == 1 {
            account = accounts[0]
        } else {
            throw CLIError("the token can use several accounts; pick one with --account: " + accountList(accounts))
        }
        let connected = try await connection.connect(token: token, account: account)
        print(
            "connected to \(connected.accountName); tunnel \(connected.tunnelName ?? "?") (\(connected.tunnelID ?? "?"))"
        )
        print("the token is in the Keychain (service dev.warren.cloudflare)")
    case "status":
        guard let account = connection.account else {
            print("not connected")
            return
        }
        print("account: \(account.accountName) (\(account.accountID))")
        print("tunnel:  \(account.tunnelName ?? "?") (\(account.tunnelID ?? "?"))")
        let zones = try await connection.zones()
        print("domains: \(zones.map(\.name).joined(separator: ", "))")
    case "disconnect":
        try await sharing.stopAll(.cloudflareDomain)
        await connection.disconnect()
        print("disconnected; domain shares stopped and the token removed from the Keychain")
    default:
        throw CLIError(shareUsage)
    }
}

private func accountList(_ accounts: [CloudflareAccountInfo]) -> String {
    accounts.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
}

/// The token from standard input, or typed at a prompt that does not echo it.
private func readToken() throws -> String {
    var token: String?
    if isatty(STDIN_FILENO) != 0 {
        var buffer = [CChar](repeating: 0, count: 1024)
        if readpassphrase("Cloudflare API token: ", &buffer, buffer.count, 0) != nil {
            token = String(cString: buffer)
        }
    } else {
        token = readLine(strippingNewline: true)
    }
    guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
        throw CLIError("no token given")
    }
    // A token is one word of plain characters; anything else is usually the wrong thing on the clipboard.
    guard token.allSatisfy({ $0.isASCII && !$0.isWhitespace && !$0.isNewline }) else {
        throw CLIError("that is not a Cloudflare API token (it has spaces or other characters a token never has). "
            + "Copy the token itself, then run this again.")
    }
    return token
}

private func printShareStatus(_ id: String?, json: Bool, sharing: SiteSharing, paths: WarrenPaths) throws {
    let ids = try id.map { [$0] } ?? SiteRegistry(paths: paths).list().map(\.id)
    let lines = ids.map { id -> ShareStatusLine in
        let record = sharing.record(for: id)
        let status = sharing.status(of: id)
        var detail: String?
        if case let .failed(cause) = status {
            detail = cause
        }
        return ShareStatusLine(
            id: id, kind: record?.kind.rawValue, status: status.word, url: status.url ?? record?.url, detail: detail,
            port: record?.port, accessEmails: record?.access.emails, accessDomains: record?.access.emailDomains
        )
    }
    if json {
        printJSON(lines)
        return
    }
    for line in lines {
        let kind = line.kind.map { " (\($0))" } ?? ""
        print(
            "\(line.id)  \(line.status)\(kind)\(line.url.map { "  \($0)" } ?? "")\(line.detail.map { "  \($0)" } ?? "")"
        )
    }
}
