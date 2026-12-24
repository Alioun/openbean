// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
import OpenBeanVoice

/// A made-up library that changes the way the app changes a real one. Its `home` also has a folder for the notes.
@MainActor
final class VaultLibrary: VaultSource {
    static let zone = TimeZone(identifier: "Europe/Berlin")!
    static let monday = try! Date("2026-12-14T10:00:00+01:00", strategy: .iso8601)

    let home = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-reader-\(UUID().uuidString)").resolvingSymlinksInPath()
    var folder: URL { home.appendingPathComponent("Library") }
    var vault: URL { home.appendingPathComponent("Vault") }

    /// Where the user is
    var zone = VaultLibrary.zone
    let todos: TodoStore
    var recordings: [UInt32: VaultRecording] = [:]
    var files: [UInt32: ConversationFile] = [:]
    /// These can't be read at the first look.
    var unreadableOnce: Set<UInt32> = []
    var transcripts: [UInt32: VaultTranscript] = [:]
    var days: [String: DayFile] = [:]
    /// Runs when a run asks for a transcript
    var reading: (UInt32) -> Void = { _ in }
    /// Runs before a change that hides something in a recording. When it throws, nothing changes.
    var hiding: (UInt32) throws -> Void = { _ in }

    init() throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Vault"), withIntermediateDirectories: true)
        todos = TodoStore(library: home.appendingPathComponent("Library"))
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    var ids: [UInt32] { Array(files.keys) }
    func recording(_ id: UInt32) -> VaultRecording? { recordings[id] }
    func conversationFile(_ id: UInt32) -> ConversationFile? { unreadableOnce.remove(id) == nil ? files[id] : .damaged(.unreadable) }
    func transcript(_ id: UInt32) -> VaultTranscript? {
        if recordings[id] == nil, transcripts[id] == nil { return VaultTranscript(spoken: [], shown: []) }
        reading(id)
        return transcripts[id]
    }
    func day(_ key: String) -> DayFile? { days[key] }

    /// Records conversations of three lines each, with a long pause between them.
    func record(_ start: Date, _ title: String, conversations: Int = 1) {
        let id = UInt32(start.timeIntervalSince1970)
        recordings[id] = VaultRecording(start: start, title: title)
        transcribe(id, (0..<conversations).flatMap { c in
            (0..<3).map { i in ConversationFile.Line(start: Double(c) * 3600 + Double(i) * 10, end: Double(c) * 3600 + Double(i) * 10 + 8, text: "\(title) \(c + 1), line \(i + 1)") }
        })
    }

    /// A new transcript of a recording, cut into conversations
    func transcribe(_ id: UInt32, _ lines: [ConversationFile.Line], dictated: Set<Int> = []) {
        let file = ConversationFile.build(lines, recordingStart: recordings[id]!.start, wallApprox: false, previous: files[id], voiceTyping: dictated)
        guard isNoted(file, id) else { return }
        transcripts[id] = VaultTranscript(spoken: lines, shown: lines.map(\.text), dictated: dictated)
        files[id] = file
    }

    /// False when the conversation has the label already, or when nobody could note that it hides something.
    @discardableResult
    func label(_ label: ConversationLabel, _ uid: Int, of id: UInt32) -> Bool {
        var file = files[id]!
        guard file.setLabel(uid, label, by: "mac"), isNoted(file, id) else { return false }
        files[id] = file
        return true
    }

    private func isNoted(_ file: ConversationFile, _ id: UInt32) -> Bool {
        guard file.hidesMore(than: files[id]) else { return true }
        return (try? hiding(id)) != nil
    }

    /// The recorder may still have the recording, and then its private times stay.
    func delete(_ id: UInt32, isOnRecorder: Bool = false) throws {
        let transcript = transcripts[id]
        try DeletedPrivateTimes.willDelete(id, files[id], lines: transcript?.spoken ?? [], dictated: transcript?.dictated ?? [], in: folder)
        let recording = home.appendingPathComponent("recording"), url = recording.appendingPathComponent("segments.json")
        try FileManager.default.createDirectory(at: recording, withIntermediateDirectories: true)
        try files[id]?.encoded().write(to: url)
        try ConversationFile.removeRecording(recording, keepingPrivateTimeFrom: isOnRecorder ? recordings[id]?.start : nil)
        files[id] = ConversationFile.load(url)
        (recordings[id], transcripts[id]) = (nil, nil)
    }

    func say(_ text: String, due: String? = nil, in id: UInt32, at: Date) throws {
        try todos.reconcile([TodoReport(text: text, mine: true, due: due.flatMap { CalendarDay($0) })],
                            from: .init(place: .conversation(ConversationRef(recording: id, uid: 0)), at: at, conversations: [0]))
    }

    func addDay(_ key: String, _ refs: [ConversationRef], marks: [DiaryMark] = []) {
        days[key] = DayFile(date: key, timeZone: Self.zone.identifier, dayStartHour: 4, signature: "x", status: .diary, conversations: refs.map { ref in
            let c = files[ref.recording]!.segments.first { $0.uid == ref.uid }!
            return DayConversation(ref: ref, wallStart: c.wallStart, wallEnd: c.wallEnd, kind: "conversation", title: "Said", summary: "It was said.")
        }, diary: Diary(overview: "A day."), model: "m", createdAt: Self.monday, marks: marks)
    }
}
