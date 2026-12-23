// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation

/// The destination a batch was approved for. It never holds a credential.
/// An API-key provider has no account OpenBean can read, so only Codex can be verified.
public struct CloudIdentity: Codable, Hashable, Sendable {
    public let provider: CloudTranscriptionProvider
    /// The Codex `modelProvider`, such as "openai".
    public let codexProvider: String?
    /// The ChatGPT user ID from Codex `account/read`, when Codex reports one.
    public let userID: String?
    /// The ChatGPT workspace from Codex's experimental `workspaceRouting`, when present.
    public let accountID: String?
    public let backendOrigin: String?
    /// The local Codex endpoint, independent of ChatGPT account verification.
    public let gatewayURL: String?

    public init(provider: CloudTranscriptionProvider, codexProvider: String? = nil, userID: String? = nil,
                accountID: String? = nil, backendOrigin: String? = nil, gatewayURL: String? = nil) {
        func clean(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        self.provider = provider
        self.codexProvider = clean(codexProvider)
        self.userID = clean(userID)
        self.accountID = clean(accountID)
        self.backendOrigin = clean(backendOrigin)
        let prefix = "http://127.0.0.1:"
        let path = "/v1"
        if provider == .codex, self.codexProvider != nil, self.codexProvider == codexProvider,
           self.userID == nil, self.accountID == nil, self.backendOrigin == nil,
           let gatewayURL, let port = UInt16(gatewayURL.dropFirst(prefix.count).dropLast(path.count)), port > 0,
           gatewayURL == "\(prefix)\(port)\(path)" {
            self.gatewayURL = gatewayURL
        } else {
            self.gatewayURL = nil
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(provider: values.decode(CloudTranscriptionProvider.self, forKey: .provider),
                      codexProvider: values.decodeIfPresent(String.self, forKey: .codexProvider),
                      userID: values.decodeIfPresent(String.self, forKey: .userID),
                      accountID: values.decodeIfPresent(String.self, forKey: .accountID),
                      backendOrigin: values.decodeIfPresent(String.self, forKey: .backendOrigin),
                      gatewayURL: values.decodeIfPresent(String.self, forKey: .gatewayURL))
    }

    public static func codex(_ provider: String) -> Self { Self(provider: .codex, codexProvider: provider) }

    /// Only a user ID names one person. A provider name or a shared workspace never does.
    public var isVerified: Bool {
        provider == .codex && codexProvider != nil && userID != nil
    }
}
#endif
