// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A folder the user picked for the note layout: an Obsidian vault or any folder of Markdown files
public struct NoteDestination: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case obsidian, markdown

        public var links: NoteLink.Style { self == .obsidian ? .wikilink : .markdown }
        public var routing: SyncDestination { self == .obsidian ? .obsidian : .markdown }
    }

    /// Names the state OpenBean keeps about this folder in the library.
    public let id: String
    public let kind: Kind
    /// Finds the folder again after it was moved or renamed
    public var bookmark: Data
    /// Where the folder was last seen, to show in Settings
    public var path: String
    public var names: NoteNames
    public var isOn: Bool
    /// Only recordings that start at this moment or later get notes here.
    public var since: Date

    public init(id: String, kind: Kind, bookmark: Data, path: String, names: NoteNames, isOn: Bool = true, since: Date) {
        self.id = id
        self.kind = kind
        self.bookmark = bookmark
        self.path = path
        self.names = names
        self.isOn = isOn
        self.since = since
    }
}

/// The names of OpenBean's folders and files. They are fixed when the user sets up the destination, so that changing the
/// app's language later moves nothing.
public struct NoteNames: Codable, Equatable, Sendable {
    /// The folder inside the user's that holds everything OpenBean writes
    public static let root = "OpenBean"

    public var work: String
    public var personal: String
    public var diary: String
    public var transcripts: String
    /// The note with every open to-do
    public var openTodos: String
    /// Stands in brackets after the name of a transcript note
    public var transcript: String

    public init(work: String = "Work", personal: String = "Personal", diary: String = "Diary", transcripts: String = "Transcripts",
                openTodos: String = "Open to-dos", transcript: String = "transcript") {
        self.work = work
        self.personal = personal
        self.diary = diary
        self.transcripts = transcripts
        self.openTodos = openTodos
        self.transcript = transcript
    }

    /// The path of one of the folders from the user's folder
    public func folder(_ name: String) -> String { "\(Self.root)/\(name)" }
}

/// Why OpenBean wrote nothing to a destination
public enum VaultProblem: Error, Equatable, Sendable {
    /// The folder is gone or in the Trash, or its disk isn't connected.
    case missing
    /// macOS doesn't let OpenBean read this file or folder. The path starts at the user's folder and is empty for the folder itself.
    case unreadable(String)
    /// The folder has no `.obsidian` in it.
    case notAVault
    /// OpenBean may not write to this folder.
    case readOnly(String)
    /// iCloud has only a placeholder for this file or folder on the device.
    case notDownloaded(String)
    /// The disk can't replace a file in one step while it keeps the old one.
    case unsafeDisk
    /// The other destination writes to this folder already, or one lies in the other's `OpenBean` folder.
    case alreadyUsed
    /// A file stands where OpenBean needs a folder.
    case blocked(String)
    /// The library's file with the private times of deleted recordings can't be read.
    case lostPrivateTimes
}
