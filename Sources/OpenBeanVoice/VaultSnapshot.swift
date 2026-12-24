// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary

/// What one run writes into the user's folder, read from the library at one moment
public struct VaultSnapshot: Sendable {
    /// A conversation that a note is about or names
    public struct Entry: Sendable {
        public var conversation: Conversation
        public var title: String
        /// The day of the diary it belongs to, such as `2026-12-18`
        public var day: String

        public init(_ conversation: Conversation, title: String, day: String) {
            self.conversation = conversation
            self.title = title
            self.day = day
        }
    }

    /// One line of a transcript, with its speaker and tone cues in the text
    public struct Line: Sendable, Equatable {
        /// Seconds from the start of the recording
        public var time: ClosedRange<Double>
        public var text: String
        public var marks: [Double]

        public init(_ time: ClosedRange<Double>, text: String, marks: [Double] = []) {
            self.time = time
            self.text = text
            self.marks = marks
        }
    }

    public struct Day: Sendable {
        public var file: DayFile
        public var todos: [ListedTodo]
        /// What was said around the marked moments, for those where something may be shown
        public var quotes: [DiaryMark: [Line]]

        public init(_ file: DayFile, todos: [ListedTodo], quotes: [DiaryMark: [Line]] = [:]) {
            self.file = file
            self.todos = todos
            self.quotes = quotes
        }
    }

    public var entries: [ConversationRef: Entry] = [:]
    /// The conversations whose notes are written
    public var conversations: Set<ConversationRef> = []
    /// Those whose notes may get another name or folder. Notes that this run doesn't write can still link to the others.
    public var movable: Set<ConversationRef> = []
    /// What was said in some of them and may be shown. The transcript notes of the others stay as they are.
    public var transcripts: [ConversationRef: [Line]] = [:]
    /// By the conversation whose note lists them
    public var todos: [ConversationRef: [ListedTodo]] = [:]
    public var days: [Day] = []
    /// The to-dos of "Open to-dos", which also has the ones closed today. Nil when the note stays as it is.
    public var openTodos: [ListedTodo]?
    /// The `segments.json` of every recording with entries. It also knows the private time that has no conversation now.
    public var files: [UInt32: ConversationFile] = [:]
    /// Recordings that a day still names and that are gone. The app can't open them.
    public var deleted: Set<UInt32> = []
    /// The user's own arrangement of a conversation note
    public var template: String?
    public var timeZone: TimeZone
    /// Tells for the notes of this and of earlier runs what they may repeat
    public var privacy: VaultPrivacy

    public init(timeZone: TimeZone = .current, privacy: VaultPrivacy) {
        self.timeZone = timeZone
        self.privacy = privacy
    }

    func quotes(_ recording: UInt32, _ lines: [Line]) -> [VaultQuote] {
        let times = lines.filter { !$0.text.isEmpty }.map(\.time)
        return times.isEmpty ? [] : [privacy.quote(recording, times)]
    }

    /// The conversation whose note lists the to-dos of a recording as a whole: the first one the wearer took part in
    func home(ofRecording id: UInt32) -> ConversationRef? {
        entries.filter { $0.key.recording == id }.min { a, b in
            (a.value.conversation.overheard ? 1 : 0, a.value.conversation.from) < (b.value.conversation.overheard ? 1 : 0, b.value.conversation.from)
        }?.key
    }

    /// The user's title comes first. A recording with one conversation shares its title with it.
    public static func title(of c: Conversation, recording: String?, isOnly: Bool, fallback: String) -> String {
        [c.edits?.title?.value, isOnly ? recording : nil, c.summary?.title, recording].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? fallback
    }
}

/// The headings and phrases of OpenBean's notes. The app passes them in its language.
public struct VaultWords: Sendable {
    public var summary = "Summary"
    public var keyPoints = "Key points"
    public var decisions = "Decisions"
    public var myTodos = "My to-dos"
    public var otherTodos = "Other people's to-dos"
    /// When nobody knows whose to-dos they are
    public var todos = "To-dos"
    public var transcript = "Transcript"
    public var overview = "Overview"
    public var highlights = "Highlights"
    public var marked = "Marked"
    public var people = "People"
    public var conversations = "Conversations"
    public var waitingFor = "Waiting for"

    public var openInApp = "Open in OpenBean"
    public var diary = "Diary"
    public var fullTranscript = "Full transcript"
    public var backToConversation = "Back to the conversation"
    public var openNote = "Open note"
    public var mentionedAgain = "mentioned again"
    public var saidByMe = "said by you"
    public var saidByOthers = "said by others"
    public var media = "media"
    public var privateTranscript = "This conversation is private, so its transcript stays in OpenBean."
    public var noSummary = "No summary was written."
    /// The title of a conversation that has none
    public var untitled = "Conversation"

    public init() {}
}
