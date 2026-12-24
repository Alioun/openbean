// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What a run did, and what it left to the user. Paths start at the user's folder.
public struct VaultReport: Equatable, Sendable {
    public var written: [String] = []
    public var removed: [String] = []
    /// Notes with the user's changes, by id. OpenBean leaves them alone.
    public var edited: [String: String] = [:]
    /// Transcripts of private conversations that OpenBean may not remove, because the user changed the file
    public var stillPrivate: [String: String] = [:]
    /// Files that couldn't be written although the folder is fine, with the reason
    public var failed: [String: String] = [:]
}

/// Writes notes into the user's folder in steps that lose nothing when the user saves at the same moment or the app stops halfway.
///
/// 1. The new text goes into a hidden file next to the note.
/// 2. The record of the note says what is about to happen.
/// 3. The two files are exchanged in one step. The hidden file now has whatever was in the note at that moment.
/// 4. If that isn't what OpenBean had read, the user saved in between and gets the file back. Otherwise it is kept for 30 days.
/// 5. The record says that it is done. A run that stopped earlier is finished or taken back by the next one.
struct VaultWriter {
    /// Where a test can change a file or stop the run
    enum Moment: CaseIterable { case read, prepared, recorded, checked, exchanged, kept }

    let kind: NoteDestination.Kind
    let folder: VaultFolder
    var clock: @Sendable () -> Date = { Date() }
    var reached: (Moment, _ path: String) throws -> Void = { _, _ in }

    private let replaced: ReplacedFiles
    private var records: VaultRecords
    private var report = VaultReport()
    /// Where each note is or will be, by id
    private var paths: [String: String] = [:]
    /// Paths of new notes
    private var planned: [String: String] = [:]
    private var finder = NoteFinder([], planned: [:])

    /// `state` is the folder in the library that belongs to this destination.
    init(root: URL, kind: NoteDestination.Kind, state: URL) throws {
        self.kind = kind
        folder = VaultFolder(root)
        replaced = ReplacedFiles(folder: state.appendingPathComponent("replaced"))
        records = try VaultRecords(folder: state.appendingPathComponent("notes"))
    }

    /// The ids of the notes OpenBean wrote here
    var ids: Set<String> { Set(records.all.keys) }

    /// Brings `notes` up to date, removes those in `removing`, and takes the link to the app out of those in `detaching`.
    ///
    /// Throws a `VaultProblem` before the first write when the folder or one of these files can't be used.
    mutating func sync(_ notes: [VaultNote], removing: [String] = [], detaching: [String] = []) throws -> VaultReport {
        try folder.check(kind: kind)
        let started = records.all.values.filter { $0.step != nil }
        for id in Set(notes.map(\.id) + removing + detaching + started.map(\.id)) {
            if let path = records[id]?.state?.path { _ = try folder.exists(path) }
        }
        report.written = []
        report.removed = []
        report.failed = [:]
        replaced.purge(at: clock())
        for record in started { try attempt(record.state?.path ?? record.id) { try $0.settle(record) } }
        if records.all.values.allSatisfy({ $0.step == nil }) {
            // Left by a run that stopped before it had a record
            for path in try folder.temporaries() { try attempt(path) { try $0.replaced.keep($0.folder.url(path), from: path, at: $0.clock()) } }
        }

        var files = Set(try folder.notes(in: NoteNames.root)), names = Set(files.map(Self.nameKey))
        for note in notes { try attempt("\(note.folder)/\(note.name).md") { try $0.rename(note, &files, &names) } }
        paths = records.all.compactMapValues { $0.state?.path }.filter { files.contains($0.value) }
        planned = [:]
        for note in notes where records[note.id]?.state == nil && !records.unreadable.contains(note.id) { try plan(note, &names) }
        paths.merge(planned) { $1 }
        for id in removing { paths[id] = nil }
        finder = NoteFinder(records.all.values, planned: planned)

        for note in notes {
            guard let path = records[note.id]?.state?.path ?? planned[note.id] else { continue }
            try attempt(path) { try $0.write(note.id, at: path) { _, links in note.text(links) } }
        }
        for id in detaching {
            guard let state = records[id]?.state else { continue }
            try attempt(state.path) { try $0.write(id, at: state.path) { doc, _ in .init(doc.withoutAppLink(state.record)) } }
        }
        for id in removing { try attempt(records[id]?.state?.path ?? id) { try $0.remove(id) } }
        return report
    }

    /// One file that can't be written doesn't stop the others. A folder that went away does.
    private mutating func attempt(_ path: String, _ body: (inout Self) throws -> Void) throws {
        do { try body(&self) } catch let problem as VaultProblem { throw problem } catch {
            try folder.check(kind: kind)
            report.failed[path] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: Places

    /// Names are unique across OpenBean's folders, because a wikilink has only the name. Case doesn't count on most disks.
    private static func nameKey(_ path: String) -> String { NoteLink.stem(path).lowercased() }

    private static func freePath(_ note: VaultNote, _ names: Set<String>) -> String {
        var name = note.name, n = 2
        while names.contains(nameKey(name + ".md")) {
            name = "\(note.name) \(n)"
            n += 1
        }
        return "\(note.folder)/\(name).md"
    }

    private mutating func plan(_ note: VaultNote, _ names: inout Set<String>) throws {
        // A note with this id that OpenBean has no record of comes from another Mac or an older library. It may hold edits.
        let wanted = "\(note.folder)/\(note.name).md"
        if names.contains(Self.nameKey(wanted)), let data = try folder.read(wanted),
           NoteDocument(utf8: data)?.property("openbean_id") == .text(note.id) {
            report.edited[note.id] = wanted
            return
        }
        let path = Self.freePath(note, names)
        planned[note.id] = path
        names.insert(Self.nameKey(path))
    }

    /// Moves a note whose title or label changed, unless a link in the user's own text would then lead nowhere.
    private mutating func rename(_ note: VaultNote, _ files: inout Set<String>, _ names: inout Set<String>) throws {
        guard var record = records[note.id], let state = record.state, files.contains(state.path), !note.isAt(state.path) else { return }
        let wanted = "\(note.folder)/\(note.name).md", old = state.path
        guard record.declinedPath != wanted, try folder.digest(old) == state.digest else { return }
        names.remove(Self.nameKey(old))
        let new = Self.freePath(note, names)
        // Only the case differs, which many disks can't tell apart.
        let isSame = new.lowercased() == old.lowercased()
        if try isSame || userLinks(to: old, breakWhenMovedTo: new) {
            names.insert(Self.nameKey(old))
            record.declinedPath = wanted
            return try records.store(record)
        }
        names.insert(Self.nameKey(new))
        record.step = .move(to: new)
        try records.store(record)
        try reached(.recorded, old)
        let folder = folder
        try folder.createFolder(note.folder)
        _ = try folder.coordinate(writing: old, .forMoving) { try folder.move(old, to: new) }
        try reached(.exchanged, old)
        try settle(record)
        files.remove(old)
        if let path = records[note.id]?.state?.path { files.insert(path) }
    }

    /// Reads every note in the user's folder except the ones only OpenBean wrote. One that can't be read may have such a link.
    private func userLinks(to old: String, breakWhenMovedTo new: String) throws -> Bool {
        let digests = Dictionary(records.all.values.compactMap(\.state).map { ($0.path, $0.digest) }) { $1 }
        for path in try folder.notes() {
            guard let data = try? folder.readUncoordinated(path) else { return true }
            if let own = digests[path], own == VaultFolder.digest(data) { continue }
            for (_, link) in NoteLink.all(in: String(decoding: data, as: UTF8.self))
                where Self.link(link, in: path, leadsTo: old) && !Self.link(link, in: path, leadsTo: new) { return true }
        }
        return false
    }

    private static func link(_ link: NoteLink, in source: String, leadsTo path: String) -> Bool {
        func key(_ s: String) -> String { "/" + NoteLink.withoutExtension(s.precomposedStringWithCanonicalMapping).lowercased() }
        let goal = key(path)
        return goal.hasSuffix(key(link.target)) || (link.style == .markdown && key(NoteFinder.path(link.target, from: source)) == goal)
    }

    // MARK: Writing

    private enum Outcome { case done, changedMeanwhile }

    private mutating func write(_ id: String, at path: String, _ text: (NoteDocument, NoteLinks) -> VaultNote.Text) throws {
        for _ in 0..<3 where try tryToWrite(id, at: path, text) == .done { return }
    }

    private mutating func tryToWrite(_ id: String, at path: String, _ text: (NoteDocument, NoteLinks) -> VaultNote.Text) throws -> Outcome {
        let state = records[id]?.state, data = try folder.read(path)
        report.edited[id] = nil
        report.stillPrivate[id] = nil
        let doc: NoteDocument
        if let state {
            // The user deleted or moved it. OpenBean doesn't write it again.
            guard let data else { return .done }
            guard VaultFolder.digest(data) == state.digest, let read = NoteDocument(utf8: data) else {
                report.edited[id] = path
                return .done
            }
            doc = read
        } else {
            // Somebody took the name. The next run finds another one.
            guard data == nil else { return .done }
            doc = NoteDocument("")
        }
        try reached(.read, path)

        let resolve = finder.resolver(from: path)
        var wanted = text(doc, NoteLinks(style: kind.links, source: path, paths: paths))
        var base = doc, since = state?.record ?? NoteSyncRecord(noteID: id, path: path)
        if let arranged = wanted.arranged {
            if state == nil {
                base = NoteDocument(arranged.text)
                let todos = Set(wanted.content.sections.filter(\.holdsTodos).map(\.key))
                since = NoteSyncRecord(noteID: id, path: path, writing: base, arranged: arranged, todoSections: todos, resolve: resolve)
            }
            let bare = Set(base.sections.filter { $0.content.heading == nil }.map(\.key))
            for i in wanted.content.sections.indices where bare.contains(wanted.content.sections[i].key) { wanted.content.sections[i].heading = nil }
        }
        let merge = base.merged(with: wanted.content, since: since, path: path, resolve: resolve)
        let new = Data(merge.document.text.utf8), next = VaultRecord.State(record: merge.record, digest: VaultFolder.digest(new))
        var record = records[id] ?? VaultRecord(id: id)
        if new == data {
            if next != state {
                record.state = next
                try records.store(record)
            }
            return .done
        }

        let folder = folder, temporary = VaultFolder.temporary(for: path, id: id)
        try folder.createFolder(path.split(separator: "/").dropLast().joined(separator: "/"))
        try folder.create(temporary, new, like: state == nil ? nil : path)
        try reached(.prepared, path)
        record.step = .write(next)
        try records.store(record)
        try reached(.recorded, path)
        try folder.coordinate(writing: path, .forReplacing) {
            guard try folder.digest(path) == state?.digest else { return }
            try reached(.checked, path)
            if state == nil { _ = try folder.move(temporary, to: path) } else { try folder.swap(temporary, path) }
            try reached(.exchanged, path)
        }
        try settle(record)
        guard records[id]?.state == next else { return .changedMeanwhile }
        report.written.append(path)
        return .done
    }

    private mutating func remove(_ id: String) throws {
        guard var record = records[id], let state = record.state, let data = try folder.read(state.path) else { return }
        guard VaultFolder.digest(data) == state.digest else {
            report.stillPrivate[id] = state.path
            return
        }
        record.step = .remove
        try records.store(record)
        try reached(.recorded, state.path)
        let folder = folder
        try folder.coordinate(writing: state.path, .forDeleting) {
            _ = try folder.move(state.path, to: VaultFolder.temporary(for: state.path, id: id))
        }
        try reached(.exchanged, state.path)
        try settle(record)
        report.edited[id] = nil
        // The user can save it again meanwhile.
        report.stillPrivate[id] = try folder.exists(state.path) ? state.path : nil
        if report.stillPrivate[id] == nil { report.removed.append(state.path) }
    }

    // MARK: Finishing a step

    /// Finds out from the files how far a step got, and finishes it or takes it back. This also ends every step that went well,
    /// so that a run after a stop takes no path of its own.
    private mutating func settle(_ record: VaultRecord) throws {
        guard let step = record.step else { return }
        var record = record
        record.step = nil
        let folder = folder
        switch step {
        case .write(let next):
            let path = next.path, temporary = VaultFolder.temporary(for: path, id: record.id)
            guard let displaced = try folder.digest(temporary) else {
                // The hidden file goes away only after the exchange, unless something else removed it.
                if try record.state == nil || folder.digest(path) != record.state?.digest { record.state = next }
                return try records.store(record)
            }
            if displaced == next.digest {
                // No exchange took place, or it was taken back.
                try records.store(record)
                return try folder.remove(temporary)
            }
            if displaced == record.state?.digest {
                try replaced.keep(folder.url(temporary), from: path, at: clock())
                try reached(.kept, path)
                record.state = next
            } else if try folder.coordinate(writing: path, .forReplacing, { try giveBack(temporary, to: path, over: next.digest) }) == false {
                record.state = next
            }
            try records.store(record)
            // What is left there now is OpenBean's text, or a save of the user's that has a copy.
            if try folder.exists(temporary) { try folder.remove(temporary) }
        case .move(let new):
            guard let old = record.state?.path else { return try records.store(record) }
            if try !folder.exists(old) || folder.digest(new) == record.state?.digest {
                record.state?.record.path = new
                record.oldPaths = record.oldPaths.filter { $0 != new && $0 != old } + [old]
                record.declinedPath = nil
            }
            try records.store(record)
        case .remove:
            guard let state = record.state else { return try records.store(record) }
            let temporary = VaultFolder.temporary(for: state.path, id: record.id)
            if let removed = try folder.digest(temporary) {
                if removed != state.digest, try folder.move(temporary, to: state.path) { return try records.store(record) }
                try replaced.keep(folder.url(temporary), from: state.path, at: clock())
                try reached(.kept, state.path)
            } else if try folder.exists(state.path) {
                return try records.store(record)
            }
            try records.remove(record.id)
        }
    }

    /// The user saved the note between OpenBean's last look and the exchange. Their file goes back to its place, and a later
    /// save that arrives meanwhile replaces an earlier one. Every save has a copy in the 30-day store.
    ///
    /// Returns false when the note has newer text of the user's already.
    private func giveBack(_ temporary: String, to path: String, over ours: String) throws -> Bool {
        guard var theirs = try folder.readUncoordinated(temporary) else { return false }
        try replaced.keepCopy(theirs, from: path, at: clock())
        guard let there = try folder.digest(path) else { return try folder.move(temporary, to: path) }
        guard there == ours else { return false }
        var expected = ours
        while true {
            try folder.swap(temporary, path)
            guard let displaced = try folder.readUncoordinated(temporary), VaultFolder.digest(displaced) != expected else { return true }
            // They saved once more. This text is the later one.
            try replaced.keepCopy(displaced, from: path, at: clock())
            expected = VaultFolder.digest(theirs)
            theirs = displaced
        }
    }
}

private extension NoteDocument {
    /// The same text without `openbean://`, for a note whose recording is gone from the library
    func withoutAppLink(_ record: NoteSyncRecord) -> NoteContent {
        NoteContent(
            properties: record.properties.keys.compactMap { name in property(name).map { NoteProperty(name, $0) } },
            sections: sections.map { s in
                let (heading, body) = s.content
                let left = s.key == "links" ? body.components(separatedBy: " · ").filter { !$0.contains("](openbean://") }.joined(separator: " · ") : body
                return .init(key: s.key, heading: heading, body: left, holdsTodos: record.sections[s.key]?.holdsTodos ?? false)
            })
    }
}
