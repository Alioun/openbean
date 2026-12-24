// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A note that repeats what was said
enum SpeechNote: String, Codable, Hashable, Sendable {
    case transcript, diary

    /// The key of its section with the speech
    var section: String { self == .transcript ? "transcript" : "marks" }

    init?(_ id: String) {
        if VaultID.isTranscript(id) { self = .transcript }
        else if VaultID.day(ofDiary: id) != nil { self = .diary }
        else { return nil }
    }
}

/// A Markdown file in the user's folder as it is now
struct VaultFile {
    let path: String
    let digest: String
    private let data: Data

    init(_ path: String, _ data: Data) {
        self.path = path
        self.data = data
        digest = VaultFolder.digest(data)
    }

    /// Reads the text each time.
    var document: NoteDocument? { NoteDocument(utf8: data) }
}

/// What one look at the bytes found, and what earlier looks still tell about the file.
struct FileEvidence: Codable, Equatable, Sendable {
    struct Match: Codable, Equatable, Sendable {
        let digest: String
        let owners: Set<String>
    }

    struct Speech: Codable, Equatable, Sendable {
        var quotes: [String: [VaultQuote]] = [:]
        var kinds: Set<SpeechNote> = []
    }

    let digest: String
    let noteID: String?
    var notes: [String: [VaultQuote]]
    var kinds: Set<SpeechNote>
    var match: Match?
    var exact = false
    var backups: Set<String> = []
    var inheritedSpeech: [String: [VaultQuote]]?
    var speechFromMatchingBytes: Speech?

    var speechFromFile: [String: [VaultQuote]] {
        inheritedSpeech.map { notes.merging($0) { ($0 + $1).unique } } ?? notes
    }

    var possibleSpeech: [String: [VaultQuote]] {
        speechFromMatchingBytes.map { speechFromFile.merging($0.quotes) { ($0 + $1).unique } } ?? speechFromFile
    }

    var possibleSpeechKinds: Set<SpeechNote> { kinds.union(speechFromMatchingBytes?.kinds ?? []) }

    func canBe(_ id: String) -> Bool {
        if noteID == id, VaultID.isConversation(id), match?.digest != digest { return true }
        if let match { return match.owners.contains(id) }
        return notes[id] != nil || noteID == id && kinds.isEmpty && VaultID.isNote(id)
    }

    /// Keep a backup's protection and its speech even when the file no longer identifies itself.
    func remembering(_ earlier: FileEvidence, replacingOriginal: Bool = false) -> Self {
        let unchanged = digest == earlier.digest
        let earlierIdentifiesText = unchanged && earlier.match?.digest == digest && !exact
        let unidentifiedEdit = noteID == nil && earlier.match != nil && earlier.match?.owners != match?.owners
        let currentIdentifiesText = exact || match?.digest == digest && !unidentifiedEdit
        let newDeclaration = replacingOriginal && !unchanged && noteID != nil && noteID != earlier.noteID
        var result = earlierIdentifiesText && earlier.exact ? earlier : self
        if earlierIdentifiesText {
            result.match = earlier.match
        } else if !currentIdentifiesText {
            result.match = newDeclaration ? match : earlier.match ?? match
        }
        if exact && unchanged || !result.exact && !(replacingOriginal && currentIdentifiesText) {
            result.kinds.formUnion(earlier.kinds)
            for (id, quotes) in earlier.notes {
                let old = unchanged ? quotes : VaultQuote.any(in: id)
                result.notes[id] = ((notes[id] ?? []) + old).unique
            }
            if let speech = earlier.inheritedSpeech { result.inherit(speech, unchanged: unchanged) }
            if let speech = earlier.speechFromMatchingBytes { result.rememberSpeechFromMatchingBytes(speech, unchanged: unchanged) }
        }
        result.backups = backups.union(earlier.backups)
        return result
    }

    mutating func inherit(_ speech: [String: [VaultQuote]], unchanged: Bool) {
        let more = unchanged ? speech : Dictionary(uniqueKeysWithValues: speech.keys.map { ($0, VaultQuote.any(in: $0)) })
        if !more.isEmpty { inheritedSpeech = (inheritedSpeech ?? [:]).merging(more) { ($0 + $1).unique } }
    }

    mutating func rememberSpeechFromMatchingBytes(_ speech: Speech, unchanged: Bool) {
        let known = possibleSpeech
        var matching = speechFromMatchingBytes ?? Speech()
        for (id, quotes) in speech.quotes {
            let extra = (unchanged ? quotes : VaultQuote.any(in: id)).filter { known[id]?.contains($0) != true }
            if !extra.isEmpty { matching.quotes[id, default: []].append(contentsOf: extra) }
        }
        matching.kinds.formUnion(speech.kinds.subtracting(kinds))
        if !matching.quotes.isEmpty || !matching.kinds.isEmpty { speechFromMatchingBytes = matching }
    }

    func originalText(in records: VaultRecords, at path: String, on disk: VaultPaths) -> VaultRecord.State? {
        guard let id = noteID, exact, !backups.contains(id), let record = records[id],
              let text = record.state ?? record.removed, text.digest == digest, disk.same(text.path, path) else { return nil }
        return text
    }

    /// Only the note in its own place uses the record's current speech in place of saved observations.
    func quotingOriginal(in records: VaultRecords, at path: String, on disk: VaultPaths) -> Self {
        guard let text = originalText(in: records, at: path, on: disk) else { return self }
        var current = self
        current.notes = [text.record.noteID: text.quotes]
        current.kinds = text.record.copiedSpeech
        current.inheritedSpeech = nil
        current.speechFromMatchingBytes = nil
        return current
    }
}

enum NoteCandidate {
    case none, file(String), several(Set<String>), notKnownYet(String)

    struct Files {
        let looks: [String: VaultFileLook]
        let memory: FileMemory
        let matches: [String: Set<String>]
        let names: [String: [String]]
        let identities: [String: [String]]
        let hasUnread: Bool

        init(_ looks: [String: VaultFileLook], memory: FileMemory = .init()) {
            self.looks = looks
            self.memory = memory
            hasUnread = looks.values.contains { $0.reading == nil }
            var matches: [String: Set<String>] = [:]
            for (path, look) in looks {
                guard let seen = look.reading?.evidence ?? look.identity.flatMap({ memory.earlierEvidence(for: $0) }) else { continue }
                for id in Set(seen.notes.keys).union([seen.noteID].compactMap { $0 }) where look.reading == nil || seen.canBe(id) {
                    matches[id, default: []].insert(path)
                }
            }
            self.matches = matches
            names = Dictionary(grouping: looks.keys, by: VaultPaths.noteName)
            identities = Dictionary(grouping: looks.keys.filter { looks[$0]?.identity != nil }) { looks[$0]!.identity! }
        }
    }

    static func protects(_ path: String, for record: VaultRecord, in files: Files, on disk: VaultPaths) -> Bool {
        let look = files.looks[path], read = look?.reading?.evidence
        let evidence = read ?? look?.identity.flatMap { files.memory.earlierEvidence(for: $0) }
        return evidence?.backups.contains(record.id) == true || record.protects(path, digest: read?.digest, on: disk)
    }

    static func select(for own: VaultRecord, in files: Files, taken: [String] = [], on disk: VaultPaths) -> Self {
        let original = own.state ?? own.removed, identity = own.placed?.file
        let returning = own.state == nil && own.removed != nil
        let named = original.map { files.names[VaultPaths.noteName($0.path)] ?? [] } ?? []
        let identified = identity.flatMap { files.identities[$0] } ?? []
        let wanted = Set(taken)
        func eligible(_ path: String) -> Bool { !protects(path, for: own, in: files, on: disk) }
        let paths = (files.matches[own.id] ?? []).union(wanted).union(named).union(identified).filter(eligible)
        if files.hasUnread {
            let places = own.places.union(own.copies).flatMap { path in
                (files.names[VaultPaths.noteName(path)] ?? []).filter { disk.same($0, path) }
            }
            if let unread = paths.union(places.filter(eligible)).sorted().first(where: { files.looks[$0]?.reading == nil }) { return .notKnownYet(unread) }
        }
        let ranked = Dictionary(grouping: paths.sorted()) { path -> Int? in
            guard let reading = files.looks[path]?.reading else { return nil }
            let evidence = reading.evidence, sameIdentity = reading.stamp.file == identity
            guard returning ? named.contains(path) || sameIdentity : evidence.noteID == own.id || !own.known.isEmpty,
                  evidence.canBe(own.id) else { return nil }
            if original.map({ disk.same($0.path, path) }) == true { return 5 }
            if sameIdentity { return 4 }
            if own.places.contains(where: { disk.same($0, path) }) {
                return own.known.contains { $0.digest == evidence.digest } ? 3 : 2
            }
            return wanted.contains(path) ? 1 : 0
        }
        guard let best = ranked.keys.compactMap({ $0 }).max(), let winners = ranked[best] else { return .none }
        return winners.count == 1 ? .file(winners[0]) : .several(Set(winners))
    }
}

/// Tells which notes a file can be, and what speech it can repeat. Everything that has to know whose file it looks at asks here.
///
/// The place alone doesn't tell, because the user can delete a note and give its name to another one. The id in the file doesn't
/// either, because the user can change it or take it out. So a file can be every note that OpenBean ever knew at its place, and the
/// one that its id names. Only text that OpenBean wrote shows which of them it is.
struct NoteOwners {
    private let records: [VaultRecords]
    private let placesIn: [VaultRecords]
    private let paths: VaultPaths
    /// The speech in the files that OpenBean wrote, by their bytes and then by note
    private var written: [String: [String: [VaultQuote]]] = [:]
    /// The kinds of notes that these files have a part of besides, by their bytes
    private var copied: [String: Set<SpeechNote>] = [:]
    /// Which notes were ever at a path, and which OpenBean has there now
    private var known: [String: Set<String>] = [:], present: [String: Set<String>] = [:]
    /// The notes that OpenBean removed, by the name they had
    private var removed: [String: Set<String>] = [:]
    private let all: Set<String>
    private var speech: [SpeechNote: Set<String>] = [:]
    /// Speech notes with each section digest, by section name.
    private var sectionOwners: [String: [String: Set<String>]] = [:]

    /// `placesIn`: the destinations whose places count, when the folder is known to be theirs. A file at the same place in another one says
    /// nothing about this one then. Its id and its text still do.
    init(_ records: [VaultRecords], paths: VaultPaths, placesIn own: [VaultRecords]? = nil) {
        self.records = records
        placesIn = own ?? records
        self.paths = paths
        all = Set(records.flatMap { Array($0.all.keys) + $0.unreadable + $0.known.externalIDs })
        for id in all {
            if let kind = SpeechNote(id) { speech[kind, default: []].insert(id) }
        }
        for record in records.flatMap(\.all.values) {
            let repeatsSpeech = SpeechNote(record.id) != nil
            for text in record.known {
                if !text.digest.isEmpty {
                    written[text.digest, default: [:]][record.id] = ((written[text.digest]?[record.id] ?? []) + text.quotes).unique
                    copied[text.digest, default: []].formUnion(text.record.copiedSpeech)
                }
                if repeatsSpeech {
                    for (key, section) in text.record.sections {
                        sectionOwners[key, default: [:]][section.written.digest, default: []].insert(record.id)
                    }
                }
            }
        }
        for records in placesIn {
            for record in records.all.values {
                for path in record.places.union(record.copies) { known[paths.key(path), default: []].insert(record.id) }
                if let path = record.state?.path { present[paths.key(path), default: []].insert(record.id) }
                if let path = (record.step == .remove ? record.state ?? record.removed : record.removed)?.path {
                    removed[VaultPaths.noteName(path), default: []].insert(record.id)
                }
            }
        }
    }

    func exactEvidence(at path: String, digest: String) -> FileEvidence? {
        guard let same = written[digest] else { return nil }
        let noteID = same.count == 1 ? same.keys.first : nil
        let original = noteID.map { id in
            placesIn.contains { $0[id]?.texts.contains { paths.same($0.path, path) } == true }
        } ?? false
        let name = VaultPaths.noteName(path)
        let backups = original ? [] : placesIn.flatMap { records in same.keys.compactMap { records[$0]?.removed } }.filter {
            $0.digest == digest && VaultPaths.noteName($0.path) != name
        }.map(\.record.noteID)
        return .init(digest: digest, noteID: noteID, notes: same,
                     kinds: copied[digest] ?? [], match: .init(digest: digest, owners: Set(same.keys)), exact: true,
                     backups: Set(backups))
    }

    func speech(atUnreadPath path: String) -> Set<String> {
        (known[paths.key(path)] ?? []).union(removed[VaultPaths.noteName(path)] ?? []).filter(Self.repeatsSpeech)
    }

    /// The possible notes and their speech. The writer and folder picker save this before changing any note.
    func look(at file: VaultFile, _ resolve: NoteLink.Resolver) -> FileEvidence {
        if let exact = exactEvidence(at: file.path, digest: file.digest) { return exact }
        let path = paths.key(file.path)
        let document = file.document
        var ids = known[path] ?? [], hasID = false
        if let id = document?.noteID, all.contains(id) || Self.repeatsSpeech(id) {
            hasID = true
            // When the place and the id agree, the notes that were there before don't count.
            if present[path]?.contains(id) == true { ids = [id] } else { ids.insert(id) }
        }
        let same = notes(in: ids, withSectionsOf: document, resolve)
        // Another note can have the same sections. That rules out only a note whose own text is known.
        let notes = Dictionary(uniqueKeysWithValues: ids.filter { same.isEmpty || mayHaveOtherText($0) }.map { ($0, VaultQuote.any(in: $0)) })
            .merging(same) { any, _ in any }
        func byName(_ kinds: Set<SpeechNote>) -> [String: [VaultQuote]] {
            guard same.isEmpty else { return notes }
            let named = (removed[VaultPaths.noteName(file.path)] ?? []).filter { SpeechNote($0).map(kinds.contains) == true }
            return notes.merging(named.map { ($0, VaultQuote.any(in: $0)) }) { known, _ in known }
        }
        guard let document else { return .init(digest: file.digest, noteID: nil, notes: notes, kinds: []) }
        // The note that its text or its id tells has one section with speech.
        let own = same.isEmpty ? (hasID ? document.noteID.map { [$0] } ?? [] : []) : Array(same.keys)
        let isConversation = (own + [document.noteID].compactMap { $0 }).contains(where: VaultID.isConversation)
        let kind = own.lazy.compactMap { id in self.speechSection(of: id).map { (id, $0) } }.first
        let texts = own.flatMap { id in records.compactMap { $0[id] } }.flatMap(\.known).filter { !$0.digest.isEmpty }
        // Every transcript has the same sections. The one with the link is missing while its conversation has no note, and has nothing else.
        let hasOwnLinks = kind?.1 == .transcript && document.sections.allSatisfy { $0.key != "links" || $0.isOneLink($0.shown.joined(separator: "\n")) }
        let written = texts.compactMap(\.record.ownSections).map { kind?.1 == .transcript && !hasOwnLinks ? $0.subtracting(["links"]) : $0 }
            + (hasOwnLinks ? [["links", "transcript"]] : [])
        let ownTexts = kind.map { kind in texts.compactMap { $0.record.sections[kind.1.section]?.written } } ?? []
        let copied = document.speech(besides: kind?.1, isKnown: !texts.isEmpty, written: written, inConversation: isConversation) { section in
            ownTexts.isEmpty ? nil : ownTexts.contains(SectionFingerprint(section.contents, holdsTodos: false, resolve: resolve))
        }
        return .init(digest: file.digest, noteID: document.noteID, notes: byName(copied), kinds: copied,
                     match: same.isEmpty ? nil : .init(digest: file.digest, owners: Set(same.keys)))
    }

    /// Whether the note can have a text that OpenBean doesn't know: its record can't be read, or another Mac wrote it
    private func mayHaveOtherText(_ id: String) -> Bool {
        let texts = records.compactMap { $0[id] }.flatMap(\.known)
        return texts.isEmpty || texts.contains { $0.digest.isEmpty } || records.contains { $0.unreadable.contains(id) }
    }

    /// The kind of the note, unless OpenBean only knows it without speech
    private func speechSection(of id: String) -> SpeechNote? {
        guard let kind = SpeechNote(id) else { return nil }
        let known = records.compactMap { $0[id] }, texts = known.flatMap(\.known)
        // OpenBean can have a record of a note that another Mac wrote, without any text.
        return texts.isEmpty || texts.contains { !$0.quotes.isEmpty } || known.contains { !($0.withheldSpeech ?? []).isEmpty } ? kind : nil
    }

    func ids(of kinds: Set<SpeechNote>) -> Set<String> {
        guard !kinds.isEmpty else { return [] }
        return kinds.reduce(into: []) { $0.formUnion(speech[$1] ?? []) }
    }

    private static func repeatsSpeech(_ id: String) -> Bool { !VaultQuote.any(in: id).isEmpty }

    /// Those of the notes whose sections are all in the text as OpenBean wrote them
    private func notes(in ids: Set<String>, withSectionsOf document: NoteDocument?, _ resolve: NoteLink.Resolver) -> [String: [VaultQuote]] {
        guard let document, let sections = VaultRecord.Sections(document, resolve) else { return [:] }
        // Every matching note has each section digest in one of the two to-do modes. Start with the smallest set of possible owners.
        let options = sections.read.map { key, forms in
            forms.map { sectionOwners[key]?[$0.digest] ?? [] }
        }
        func count(_ options: [Set<String>]) -> Int { options.reduce(0) { $0 + $1.count } }
        let smallest = options.min { count($0) < count($1) } ?? []
        let candidates = smallest.reduce(into: ids) { $0.formUnion($1) }
        var found: [String: [VaultQuote]] = [:]
        for record in records.flatMap({ r in candidates.compactMap { r[$0] } }) {
            let same = record.known.filter { $0.wrote(sections) }
            if !same.isEmpty { found[record.id] = ((found[record.id] ?? []) + same.flatMap(\.quotes)).unique }
        }
        return found
    }
}

extension NoteDocument {
    /// The kinds of notes that the file has a part of, by sections with speech. One of the kind `own` is the note's own. A conversation's
    /// note has a section for the transcript too, with only the link to it, or a sentence that it is private.
    /// `isKnown`: whether OpenBean knows a text of the note.
    /// `written`: the sections that the note had, for each of these texts. Without one, any section can come from another note.
    /// `isAsWritten`: whether the note's own section with speech still says what OpenBean wrote. Nil when OpenBean doesn't know its text.
    func speech(besides own: SpeechNote?, isKnown: Bool = true, written: [Set<String>], inConversation isConversation: Bool,
                isAsWritten: (NoteSection) -> Bool?) -> Set<SpeechNote> {
        // The user can also have copied the end of a diary's marked moments together with the next section. Only that section tells then.
        // A diary's one section of marked moments is its own, also when it isn't in a text of it that OpenBean knows. It can still have come
        // with the end of a transcript.
        func isForeign(_ keys: some Collection<String>) -> Bool {
            let all = Set(keys)
            return all.count < keys.count || !all.isEmpty && !written.contains { $0.isSuperset(of: all) }
        }
        let keys = sections.map(\.key), mayHaveTranscript = isForeign(keys)
        // A diary whose text nobody knows already counts as one that can repeat every recording. Its sections tell nothing about a second one.
        let hasForeign = if own == .diary, !isKnown { Set(keys).count < keys.count }
            else if own == .diary, keys.count(where: { $0 == "marks" }) == 1 { isForeign(keys.filter { $0 != "marks" }) } else { mayHaveTranscript }
        let diaries = (own == .diary && hasForeign ? 1 : 0) + sections.count { $0.key == "marks" }
        let transcripts = sections.count { section in
            guard section.key == "transcript" else { return false }
            if own == .transcript { return true }
            // The user can have put a line of speech into the heading.
            if Self.time.isIn(section.shown.joined(separator: "\n")) { return true }
            return !isConversation && !section.content.body.isEmpty && !section.isOneLink(section.content.body)
        }
        let kinds = Set([(SpeechNote.transcript, transcripts), (.diary, diaries)].filter { $1 > ($0 == own ? 1 : 0) }.map(\.0))
        // Markers that OpenBean didn't put there tell that something was copied. Where they stand doesn't tell which text came with them, so
        // all speech counts then, except for that in the note's own section when it still says what OpenBean wrote. Other text can have come
        // into it, also with markers that pair up.
        let inProperties = properties?.text.replacing("\\n", with: "\n") ?? "", hasMarkedProperties = Self.hasMarker(inProperties)
        let isMarked = hasMarkedProperties || blocks.contains { lines(of: $0).contains(where: Self.hasMarker) }
        guard mayHaveTranscript || isMarked else { return kinds }
        return kinds.union([SpeechNote.transcript, .diary].filter { kind in
            guard kind == .transcript || hasForeign || isMarked else { return false }
            func text(_ isIncluded: (Block) -> Bool) -> String {
                blocks.indices.map { i in
                    if case .section(let s) = blocks[i], kind == own, s.key == kind.section, isAsWritten(s) ?? !isMarked { return "\n" }
                    return isIncluded(blocks[i]) ? lines(of: blocks[i]).joined() : "\n"
                }.joined()
            }
            func hasQuote(_ text: String) -> Bool { Self.quote.isIn(Self.comment.replacing(in: text)) }
            let all = text { _ in true } + "\n" + inProperties
            guard kind == .diary else { return Self.time.isIn(all) }
            // The user can have copied a moment's quote without the line above it. When every marker has its other half, they put it into a
            // section. A quote in their own text is theirs then.
            return Self.moment.isIn(all) || hasQuote(isMarked ? all : text { if case .section = $0 { true } else { false } })
        })
    }

    private func lines(of block: Block) -> [String] {
        switch block {
        case .text(let lines): lines
        case .section(let s): s.lines
        }
    }

    /// Whether the text has a marker anywhere, also in a quote or beside other words
    public static func hasMarker(_ text: String) -> Bool { text.contains("openbean") && !marker.groups(in: text).isEmpty }

    /// One with a backslash is text that OpenBean wrote.
    private static let marker = NotePattern(#"(?<!\\)<!--\s*(?:openbean:|/openbean)"#)
    /// The time of a transcript's line. The user can put anything before it, such as a task's box. A link can have a time as its label.
    private static let time = NotePattern(#"\[\d+(?::\d\d)+\](?!\()"#)
    /// The start of a diary's marked moment. Its quote follows, however the user broke, indented or marked the lines.
    private static let moment = NotePattern(#"\*\*~?\d[^*\n]*\*\* ·"#)
    /// The sign of a quote. The user can put anything before it, and Markdown needs no space after it. The end of a comment isn't one.
    private static let quote = NotePattern(#">[ \t]|(?<!--)>[^\r\n]"#)
    /// What tells that text can be speech
    fileprivate static let speech = [time, moment, quote]
    /// A comment on one line, another tag or a link's place, whose end isn't the sign of a quote
    private static let comment = NotePattern(#"<!--[^>\n]*-->|</?[A-Za-z][^<>\n]*>|(?<=\]\()<[^<>\n]*>"#)
}

private extension NotePattern {
    /// Whether the text has it in any spelling. A link's label and some editors put a backslash before brackets and other signs.
    func isIn(_ text: String) -> Bool { !groups(in: text.replacing("\\", with: "")).isEmpty }
}

private extension NoteSection {
    /// The words of a link can be speech too.
    func isOneLink(_ text: String) -> Bool {
        guard let (range, link) = NoteLink.all(in: text).first, range == text.startIndex..<text.endIndex else { return false }
        let words = [link.label, link.title, link.fragment, link.target].compactMap { $0 }.joined(separator: "\n")
        return !NoteDocument.speech.contains { $0.isIn(words) }
    }
}
