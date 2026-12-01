// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Which model server the scratchpad's assistant uses, and for what. Kept in `config/scratchpad/assistant.json`; the
/// API key is kept in the Keychain, never in the file. Off until the user turns it on. See spec 050.
public struct AssistantSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// The OpenAI-compatible base address, with its `/v1`.
    public var endpoint: String
    /// The model for writing code from a description and explaining errors.
    public var model: String?
    /// The model for suggestions while typing; nil uses `model`. A small model made for code is faster.
    public var inlineModel: String?
    /// Grey suggestions at the cursor while typing.
    public var inlineSuggestions: Bool
    /// Allow an address that is not this Mac. Code is sent there.
    public var allowRemote: Bool

    public static let defaultEndpoint = "http://127.0.0.1:8000/v1"
    public static let standard = AssistantSettings(
        enabled: false, endpoint: defaultEndpoint, model: nil, inlineModel: nil, inlineSuggestions: true,
        allowRemote: false
    )

    public init(
        enabled: Bool, endpoint: String, model: String?, inlineModel: String?, inlineSuggestions: Bool,
        allowRemote: Bool
    ) {
        self.enabled = enabled
        self.endpoint = endpoint
        self.model = model
        self.inlineModel = inlineModel
        self.inlineSuggestions = inlineSuggestions
        self.allowRemote = allowRemote
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = Self.standard
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? standard.enabled
        endpoint = try container.decodeIfPresent(String.self, forKey: .endpoint) ?? standard.endpoint
        model = try container.decodeIfPresent(String.self, forKey: .model)
        inlineModel = try container.decodeIfPresent(String.self, forKey: .inlineModel)
        inlineSuggestions = try container.decodeIfPresent(Bool.self, forKey: .inlineSuggestions)
            ?? standard.inlineSuggestions
        allowRemote = try container.decodeIfPresent(Bool.self, forKey: .allowRemote) ?? standard.allowRemote
    }

    /// The model for inline suggestions.
    public var modelForInline: String? {
        inlineModel?.isEmpty == false ? inlineModel : model
    }

    /// The Keychain entry for an endpoint's API key: one per server address.
    public static func keyStore(for endpoint: String) -> KeychainTokenStore {
        let account = URL(string: endpoint).map { "\($0.host ?? "")\($0.port.map { ":\($0)" } ?? "")" } ?? endpoint
        return KeychainTokenStore(service: "dev.warren.assistant", account: account,
                                  label: "Warren: model server API key")
    }
}

public extension ScratchStore {
    private var assistantFile: URL {
        paths.scratchpadDirectory.appendingPathComponent("assistant.json")
    }

    func assistantSettings() -> AssistantSettings {
        guard let data = try? Data(contentsOf: assistantFile),
              let settings = try? JSONDecoder().decode(AssistantSettings.self, from: data) else { return .standard }
        return settings
    }

    func setAssistantSettings(_ settings: AssistantSettings) throws {
        try FileManager.default.createDirectory(at: paths.scratchpadDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: assistantFile, options: .atomic)
    }
}
