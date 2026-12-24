// SPDX-License-Identifier: Apache-2.0

/// Where OpenBean writes copies of a conversation
public enum SyncDestination: CaseIterable, Sendable, Hashable {
    case obsidian, markdown, reminders, todoist, notion, mirror
}

/// The parts of a conversation that are routed on their own
public enum ConversationPart: CaseIterable, Sendable, Hashable {
    case transcript
    case summary
    /// Key points with decisions
    case keyPoints
    case todos
    /// People with projects
    case people
    /// Place with calendar event
    case place
    case diaryLine
    case rollupLines
}

/// Which part of a conversation goes where
public enum Routing {
    /// The Standard preset. A conversation without a label counts as personal.
    public static func standard(_ part: ConversationPart, to destination: SyncDestination, label: ConversationLabel?,
                                overheard: Bool) -> Bool {
        let isPrivate = label == .private
        switch part {
        case .transcript:
            return !isPrivate && [.obsidian, .markdown, .mirror].contains(destination)
        case .summary, .keyPoints, .place, .diaryLine:
            return [.obsidian, .markdown, .mirror].contains(destination)
        case .people:
            return !overheard && [.obsidian, .markdown, .mirror].contains(destination)
        case .todos:
            return !overheard && !(isPrivate && [.todoist, .notion].contains(destination))
        case .rollupLines:
            return !overheard && [.obsidian, .markdown].contains(destination)
        }
    }

    /// Whether a to-do goes there. One said in several places goes when any of them lets it. `conversation` finds the
    /// conversation of a place, and a to-do of a whole recording counts as personal.
    public static func standard(todoFrom places: [TodoPlace], to destination: SyncDestination,
                                conversation: (ConversationRef) -> Conversation?) -> Bool {
        places.isEmpty || places.contains { place in
            let c = place.conversation.flatMap(conversation)
            return standard(.todos, to: destination, label: c?.label?.value, overheard: c?.overheard ?? false)
        }
    }
}
