// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary

/// The user's answer to "Summarise anyway": one summary of a private conversation, as it was when they pressed the button,
/// by the service that was chosen then. Writing it can take several requests.
public struct SummaryPermission: Sendable, Equatable {
    public let conversation: ConversationRef
    private let hash: String
    private let destination: Destination

    public init(_ c: Conversation, of recording: UInt32, by backend: any LLMBackend) {
        conversation = ConversationRef(recording: recording, uid: c.uid)
        hash = c.hash
        destination = Destination(backend)
    }

    public func covers(_ c: Conversation, by backend: any LLMBackend) -> Bool {
        let now = Destination(backend)
        return c.uid == conversation.uid && c.hash == hash && now.service == destination.service
            && now.sendsTextOffDevice == destination.sendsTextOffDevice
            && (destination.model == nil || destination.model == now.model)
    }

    private struct Destination: Equatable {
        let service: String
        /// An agent and a command-line tool name their model only with a reply. Nil until then.
        let model: String?
        let sendsTextOffDevice: Bool

        init(_ backend: any LLMBackend) {
            sendsTextOffDevice = backend.sendsTextOffDevice
            let name = backend.modelName
            switch backend {
            case let server as LLMService:
                (service, model) = (server.endpoint.absoluteString, name)
            case is AgentBridge:
                (service, model) = (AgentBridge.fallbackName, name == AgentBridge.fallbackName ? nil : name)
            #if os(macOS)
            case let tool as CLIBackend:
                (service, model) = (tool.cli.modelPrefix, tool.board.model(tool.cli))
            #endif
            default:
                (service, model) = ("", name)
            }
        }
    }
}
