// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import XCTest

/// What a to-do goes through when the words of its recording change: a cut, then a new summary of each changed conversation.
final class TodoIdentityTests: XCTestCase {
    private var fake: FakeLibrary!
    private var store: TodoStore!
    private let t0 = Date(timeIntervalSince1970: 1_797_586_500)

    override func setUpWithError() throws {
        fake = try FakeLibrary()
        store = TodoStore(library: fake.folder)
    }

    override func tearDown() { fake.remove() }

    private func talk(_ start: Double, _ count: Int, _ word: String = "tax") -> [ConversationFile.Line] {
        (0..<count).map { .init(start: start + Double($0) * 10, end: start + Double($0) * 10 + 8, text: "\(word) \($0)") }
    }

    private func build(_ lines: [ConversationFile.Line], previous: ConversationFile? = nil, hardGap: Double = 300) -> ConversationFile {
        ConversationFile.build(lines, recordingStart: t0, wallApprox: false, params: Segmenter.Params(hardGap: hardGap), previous: previous)
    }

    private func place(_ uid: Int) -> TodoPlace { .conversation(ConversationRef(recording: 1, uid: uid)) }

    /// Summarizes the conversations of `file` that need it, each with the to-dos given for its `uid`.
    private func summarize(_ file: inout ConversationFile, _ todos: [Int: [String]]) throws {
        let uids = Set(file.segments.map(\.uid))
        for i in file.segments.indices where file.segments[i].kind == nil {
            let c = file.segments[i]
            try store.reconcile((todos[c.uid] ?? []).map { TodoReport(text: $0) },
                                from: .init(place: place(c.uid), at: c.wallStart, conversations: uids))
            file.segments[i].kind = "conversation"
            file.segments[i].summary = ConversationSummary(title: "Talk")
        }
        try store.dropLostConversations(of: 1, conversations: uids)
    }

    /// Two talks. The user ticked the to-do of the second one and gave it another wording.
    private func ticked(_ lines: [ConversationFile.Line]) throws -> (file: ConversationFile, id: TodoID) {
        var file = build(lines)
        try summarize(&file, [0: ["Book the room"], 1: ["Send Priya the quote"]])
        var t = try XCTUnwrap(store.todos(in: [place(1)]).first)
        t.text = Stamped("Send the quote to Priya and Tom", at: t0 + 9000, by: "mac")
        try store.apply(TodoChange(saved: [t]))
        try store.setStatus(t.id, .done, at: t0 + 9001, by: "mac")
        return (file, t.id)
    }

    private func check(_ id: TodoID, in place: TodoPlace, line: UInt = #line) {
        let list = TodoStore(library: fake.folder).todos(in: [place])
        XCTAssertEqual(list.map(\.id), [id], line: line)
        XCTAssertEqual(list.first?.status, .done, line: line)
        XCTAssertEqual(list.first?.text.value, "Send the quote to Priya and Tom", line: line)
    }

    func testWordListFixKeepsTickAndEdit() throws {
        var lines = talk(0, 6) + talk(1000, 6)
        let (old, id) = try ticked(lines)
        lines[8].text = "Priya"
        var new = build(lines, previous: old)
        try summarize(&new, [1: ["Send Priya the quote"]])
        check(id, in: place(1))
        XCTAssertEqual(store.todos.count, 2)
    }

    func testNewTranscriptionKeepsTickAndEdit() throws {
        let (old, id) = try ticked(talk(0, 6) + talk(1000, 6))
        var new = build(talk(2, 6, "steuer") + talk(1003, 5, "steuer"), previous: old)
        try summarize(&new, [0: ["Book the room"], 1: []])
        check(id, in: place(1))
        XCTAssertEqual(store.todos.count, 2)
    }

    /// The cut joins both talks. The longer one keeps its number, and the to-do of the other one moves along with its words.
    func testNewCutKeepsTickAndEdit() throws {
        let lines = talk(0, 4) + talk(400, 12)
        let (old, id) = try ticked(lines)
        let room = try XCTUnwrap(store.todos(in: [place(0)]).first)
        try store.setStatus(room.id, .done, at: t0 + 9002, by: "mac")
        var new = build(lines, previous: old, hardGap: 600)
        XCTAssertEqual(new.segments.map(\.uid), [1])
        try summarize(&new, [1: ["Book the room for Friday", "Send Priya the quote"]])
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.id), [room.id, id])
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.status), [.done, .done])
        XCTAssertEqual(store.todos.count, 2)
    }
}
