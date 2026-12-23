// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import XCTest

final class TodoStoreTests: XCTestCase {
    private var fake: FakeLibrary!
    private var folder: URL { fake.folder.appendingPathComponent("todos") }
    private let t0 = Date(timeIntervalSince1970: 1_797_586_500)
    private let a = TodoID("ob-aaaaaa")!, b = TodoID("ob-bbbbbb")!

    override func setUpWithError() throws { fake = try FakeLibrary() }
    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        fake.remove()
    }

    private func place(_ uid: Int) -> TodoPlace { .conversation(ConversationRef(recording: 1, uid: uid)) }

    private func todo(_ id: TodoID, _ text: String, _ place: TodoPlace, position: Int = 0) -> Todo {
        Todo(id: id, TodoReport(text: text),
             at: TodoMention(place: place, at: t0 + Double(place.conversation?.uid ?? 0) * 600, position: position))
    }

    private func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    func testARecordComesBackAsItWasWritten() throws {
        var t = todo(a, "Send the quote", place(3))
        t.due = Stamped(CalendarDay("2026-12-20"), at: t0 + 5, by: "mac")
        t.mine = true
        t.owner = "Priya"
        t.setStatus(.done, at: t0 + 60, by: "phone")
        t.apps = ["ticktick": TodoAppCopy(item: "i1", list: "Work", text: "Send", status: .open, due: nil)]
        var typed = todo(b, "Buy stamps", .recording(1))
        typed.origin = .app("ticktick")
        try TodoStore(library: fake.folder).apply(TodoChange(saved: [t, typed]))

        let store = TodoStore(library: fake.folder)
        XCTAssertEqual(store.todos, [a: t, b: typed])
        XCTAssertEqual(store.todos[a]?.history.map(\.value), [.open, .done])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("ob-aaaaaa.json"))) as? [String: Any]
        XCTAssertEqual(json?["origin"] as? String, "1#3")
        XCTAssertEqual((json?["mentions"] as? [[String: Any]])?.first?["place"] as? String, "1#3")
    }

    func testEveryFileIsReadHoweverManyThereAre() throws {
        let store = TodoStore(library: fake.folder), newID = store.idGenerator()
        for count in 1...9 {
            try store.apply(TodoChange(saved: [todo(newID(), "To-do \(count)", place(count))]))
            XCTAssertEqual(TodoStore(library: fake.folder).todos, store.todos)
            XCTAssertEqual(store.todos.count, count)
        }
    }

    func testAnUnreadableFileIsNeverOverwrittenOrTakenForEmpty() throws {
        try TodoStore(library: fake.folder).apply(TodoChange(saved: [todo(b, "Fine", place(0))]))
        let broken = folder.appendingPathComponent("ob-aaaaaa.json")
        // Half a file, and a record without the status every to-do begins with
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(todo(a, "Old", place(0)))) as? [String: Any])
        record["history"] = [Any]()
        for data in [Data("{\"id\":".utf8), try JSONSerialization.data(withJSONObject: record)] {
            try data.write(to: broken)
            let store = TodoStore(library: fake.folder)
            XCTAssertEqual(Array(store.todos.keys), [b])
            XCTAssertEqual(store.unreadable, ["ob-aaaaaa.json"])
            XCTAssertThrowsError(try store.apply(TodoChange(saved: [todo(a, "New", place(0))])))
            XCTAssertThrowsError(try store.setStatus(a, .done, by: "mac"))
            XCTAssertEqual(try Data(contentsOf: broken), data)
        }
    }

    func testAFolderThatCannotBeListedRefusesEveryChange() throws {
        try TodoStore(library: fake.folder).apply(TodoChange(saved: [todo(a, "Fine", place(0))]))
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder.path)
        let store = TodoStore(library: fake.folder)
        XCTAssertFalse(store.isReadable)
        XCTAssertThrowsError(try store.reconcile([TodoReport(text: "New")], from: .init(place: place(0), at: t0, conversations: [0])))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertEqual(try files(), ["ob-aaaaaa.json"])
    }

    func testRemovedTodosLeaveNoFile() throws {
        let store = TodoStore(library: fake.folder)
        try store.apply(TodoChange(saved: [todo(a, "One", place(0)), todo(b, "Two", place(0))]))
        try store.apply(TodoChange(removed: [a]))
        XCTAssertEqual(try files(), ["ob-bbbbbb.json"])
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.id), [b])
    }

    func testTodosOfARecordingFollowItsConversations() throws {
        let store = TodoStore(library: fake.folder), c = TodoID("ob-cccccc")!, d = TodoID("ob-dddddd")!
        var shared = todo(a, "In both", place(10), position: 1)
        shared.add(TodoMention(place: place(2), at: t0 + 1200, position: 0))
        try store.apply(TodoChange(saved: [todo(b, "First of ten", place(10)), shared, todo(c, "Whole recording", .recording(1)),
                                           todo(d, "Second of two", place(2), position: 1)]))
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.id), [a, d, b, c])
        XCTAssertEqual(store.todos(in: [place(10)]).map(\.id), [b, a])
        XCTAssertEqual(store.todos(ofRecording: 2), [])
    }

    func testADayListsTheWearersTodosFirstAndEachOnce() throws {
        let store = TodoStore(library: fake.folder), c = TodoID("ob-cccccc")!
        var mine = todo(b, "Mine", place(1)), both = todo(a, "Said twice", place(0))
        mine.mine = true
        both.add(TodoMention(place: place(1), at: t0 + 600, position: 1))
        try store.apply(TodoChange(saved: [mine, both, todo(c, "Another day", place(2))]))
        let places = [place(0), place(1)]
        XCTAssertEqual(store.listed(in: places, day: "2026-12-14") { _ in ([], []) }.compactMap(\.record?.id), [b, a])
        XCTAssertEqual(store.listed(in: places, cap: 1) { _ in ([], []) }.compactMap(\.record?.id), [b])
    }

    func testASummaryListsTheRecordsAsTheyAreNow() {
        var mine = todo(a, "Send the quote", place(0)), other = todo(b, "Book the room", place(0))
        mine.mine = true
        other.owner = "Priya"
        var labelled = ConversationSummary(todos: ["Old wording"], mine: []), unlabelled = ConversationSummary(todos: ["Old wording"])
        labelled.list([other, mine])
        unlabelled.list([other, mine])
        XCTAssertEqual(labelled.todos, ["Book the room (Priya)", "Send the quote"])
        XCTAssertEqual(labelled.myTodos, ["Send the quote"])
        XCTAssertEqual(unlabelled.todos, labelled.todos)
        XCTAssertNil(unlabelled.mine)
    }

    func testTickingTwiceWritesOneStatusChange() throws {
        let store = TodoStore(library: fake.folder)
        try store.apply(TodoChange(saved: [todo(a, "One", place(0))]))
        try store.setStatus(a, .done, at: t0 + 1, by: "mac")
        try store.setStatus(a, .done, at: t0 + 2, by: "mac")
        XCTAssertEqual(TodoStore(library: fake.folder).todos[a]?.history, [Stamped(.open, at: t0, by: Todo.summary), Stamped(.done, at: t0 + 1, by: "mac")])
    }

    func testLineNamesTheOwnerOnce() {
        var t = todo(a, "Send the quote", place(0))
        t.owner = "Priya"
        XCTAssertEqual(t.line, "Send the quote (Priya)")
        t.text.value = "priya sends the quote"
        XCTAssertEqual(t.line, "priya sends the quote")
    }
}
