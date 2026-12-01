// SPDX-License-Identifier: Apache-2.0

import Foundation
import Security

/// Where a secret such as the Cloudflare API token is kept. A protocol so tests never touch the Keychain.
public protocol TokenStore: Sendable {
    func read() -> String?
    func save(_ token: String) throws
    func delete()
}

public enum KeychainError: Error, Equatable, LocalizedError, Sendable {
    case status(OSStatus)

    public var errorDescription: String? {
        switch self {
        case let .status(code):
            "the Keychain refused to store the token (" + ((SecCopyErrorMessageString(code, nil) as String?)
                ?? "status \(code)") + ")"
        }
    }
}

/// A generic password in the login Keychain. The token never goes to a file or a log.
public struct KeychainTokenStore: TokenStore {
    public let service: String
    public let account: String
    /// What Keychain Access shows for the item.
    public let label: String

    public init(
        service: String = "dev.warren.cloudflare", account: String = "api-token",
        label: String = "Warren: Cloudflare API token"
    ) {
        self.service = service
        self.account = account
        self.label = label
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func read() -> String? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ token: String) throws {
        let data = Data(token.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess {
            return
        }
        guard update == errSecItemNotFound else { throw KeychainError.status(update) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = label
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError.status(added) }
    }

    public func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// Keeps the token in memory. For tests and previews.
public final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(_ token: String? = nil) {
        self.token = token
    }

    public func read() -> String? {
        lock.withLock { token }
    }

    public func save(_ token: String) throws {
        lock.withLock { self.token = token }
    }

    public func delete() {
        lock.withLock { token = nil }
    }
}
