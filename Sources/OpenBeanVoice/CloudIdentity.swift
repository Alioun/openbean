// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation

/// The account a batch was approved for. It never holds a credential.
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

    public init(provider: CloudTranscriptionProvider, codexProvider: String? = nil, userID: String? = nil,
                accountID: String? = nil, backendOrigin: String? = nil) {
        func clean(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        self.provider = provider
        self.codexProvider = clean(codexProvider)
        self.userID = clean(userID)
        self.accountID = clean(accountID)
        self.backendOrigin = clean(backendOrigin)
    }

    public static func codex(_ provider: String) -> Self { Self(provider: .codex, codexProvider: provider) }

    /// Only a user ID names one person. A provider name or a shared workspace never does.
    public var isVerified: Bool {
        provider == .codex && codexProvider != nil && userID != nil
    }
}
#endif
