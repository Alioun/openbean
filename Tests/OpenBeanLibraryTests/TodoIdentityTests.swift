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
    private func summarize(_ file: inout ConversationFile, _ todos: [Int: [String]], only uids: Set<Int>? = nil) throws {
        for i in file.segments.indices where uids?.contains(file.segments[i].uid) ?? (file.segments[i].kind == nil) {
            let c = file.segments[i]
            try store.reconcile((todos[c.uid] ?? []).map { TodoReport(text: $0) },
                                from: .init(c, of: 1, in: file))
            file.segments[i].kind = "conversation"
            file.segments[i].summary = ConversationSummary(title: "Talk")
        }
        try store.dropLostConversations(of: 1, in: file)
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

    /// A private conversation that was always apart changes nothing for the others.
    func testAWordListFixBesideAPrivateConversationMakesNoSecondTodo() throws {
        var lines = talk(0, 6) + talk(1000, 6)
        var (old, id) = try ticked(lines)
        XCTAssertTrue(old.setLabel(0, .private, by: "mac"))
        old.segments[0].summary = nil
        lines[8].text = "Priya"
        var new = build(lines, previous: old)
        try summarize(&new, [1: ["Send Priya the quote"]], only: [1])
        check(id, in: place(1))
        XCTAssertEqual(store.todos.count, 2)
    }

    /// The model outside the device writes the public half again. The private half has no summary yet.
    func testASplitKeepsTheTodoOfThePrivateHalf() throws {
        let lines = talk(0, 8) + talk(400, 4)
        let alice = "Send the signed consent form to Alice", bob = "Send the signed consent form to Bob"
        var whole = build(lines, hardGap: 600)
        try summarize(&whole, [0: ["Book the room", alice, "Call the clinic"]])
        var file = build(lines, previous: whole)
        XCTAssertTrue(file.setLabel(1, .private, by: "mac"))
        // It stays known after another cut, and in the files
        file = try JSONDecoder().decode(ConversationFile.self, from: build(lines, previous: file, hardGap: 299).encoded())
        store = TodoStore(library: fake.folder)
        try summarize(&file, [0: ["Book the room", bob]], only: [0])
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.text.value), ["Book the room", bob, alice, "Call the clinic"])
        // Its own summary takes them over, and then they leave the public half
        try summarize(&file, [1: [alice]], only: [1])
        try summarize(&file, [0: ["Book the room", bob]], only: [0])
        XCTAssertEqual(store.todos(in: [place(0)]).map(\.text.value), ["Book the room", bob])
        XCTAssertEqual(store.todos(in: [place(1)]).map(\.text.value), [alice])
        // From now on the public half's to-dos are its own
        try summarize(&file, [0: ["Book the room"]], only: [0])
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.text.value), ["Book the room", alice])
    }

    /// The private half never gets a summary. The public half's own to-dos still come and go with its summaries.
    func testNewWordingsBesideAPrivateHalfDontPileUp() throws {
        let lines = talk(0, 8) + talk(400, 4, "Call the clinic")
        var whole = build(lines, hardGap: 600)
        try summarize(&whole, [0: ["Call the clinic"]])
        var file = build(lines, previous: whole)
        XCTAssertTrue(file.setLabel(1, .private, by: "mac"))
        for text in ["Write to the committee", "Mail the committee", "Order the tickets"] {
            try summarize(&file, [0: [text]], only: [0])
            XCTAssertEqual(store.todos(ofRecording: 1).map(\.text.value), [text, "Call the clinic"])
        }
    }

    /// A new transcript hears only a few of a private conversation's words, so its to-do has no new summary to come from.
    func testAPrivateConversationThatGotTooShortKeepsItsTodo() throws {
        var file = build(talk(0, 10) + talk(1000, 8))
        try summarize(&file, [0: ["Call the clinic"]])
        for isPrivate in [true, false] {
            XCTAssertTrue(file.setLabel(0, isPrivate ? .private : .personal, by: "mac"))
            let short = build(talk(0, 1) + talk(1000, 8), previous: file)
            XCTAssertEqual(short.segments[0].uid, 0)
            try store.reconcile([], from: .init(short.segments[0], of: 1, in: short, isWritten: false))
            XCTAssertEqual(store.todos(ofRecording: 1).map(\.text.value), isPrivate ? ["Call the clinic"] : [])
        }
    }

    /// Its own conversation is gone, and the private one never gets a summary from a cloud model.
    func testAPublicTodoOfALostConversationGoesBesideAPrivateOne() throws {
        let a = talk(0, 7)
        var file = build(a + talk(400, 6) + talk(1000, 7), hardGap: 120)
        try summarize(&file, [1: ["Order the tiles"]])
        XCTAssertTrue(file.setLabel(2, .private, by: "mac"))
        var now = build(a + talk(1002, 7), previous: file, hardGap: 120)
        XCTAssertEqual(now.segments.map(\.uid), [0, 2])
        XCTAssertNil(now.segments[1].kind)
        now.segments[0].kind = nil
        try store.dropLostConversations(of: 1, in: now)
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.text.value), ["Order the tiles"], "its words may be in the other one")
        try summarize(&now, [:], only: [0])
        XCTAssertEqual(store.todos(ofRecording: 1), [])
    }

    /// The first new transcript joins it with a few words, and the second one hears only those.
    func testAPrivateConversationKeepsItsTodoThroughTwoTranscripts() throws {
        var file = build(talk(0, 7))
        try summarize(&file, [0: ["Call the clinic"]])
        XCTAssertTrue(file.setLabel(0, .private, by: "mac"))
        file = build(talk(0, 7) + talk(140, 1), previous: file)
        file = build(talk(140, 1), previous: file)
        XCTAssertEqual(file.segments.map(\.uid), [0])
        try store.reconcile([], from: .init(file.segments[0], of: 1, in: file, isWritten: false))
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.text.value), ["Call the clinic"])
        try store.reconcile([], from: .init(file.segments[0], of: 1, in: file))
        XCTAssertEqual(store.todos(ofRecording: 1), [], "a summary of its own counts for all its words")
    }

    /// The new transcript changed the private words, and no model on the device writes a new summary.
    func testADayStillListsATickedTodoOfAPrivateConversation() throws {
        var lines = talk(0, 6)
        var file = build(lines)
        try summarize(&file, [0: ["Call the clinic"]])
        try store.setStatus(XCTUnwrap(store.todos.keys.first), .done, at: t0 + 300, by: "mac")
        XCTAssertTrue(file.setLabel(0, .private, by: "mac"))
        lines[2].text += " again"
        let new = build(lines, previous: file)
        XCTAssertNil(new.segments[0].summary)
        XCTAssertEqual(store.listed(in: new.segments.todoPlaces(of: 1, only: 0)) { _ in ([], []) }.map(\.isDone), [true])
        XCTAssertEqual(new.segments.todoPlaces(of: 1, only: 7), [.recording(1)])
    }
}
