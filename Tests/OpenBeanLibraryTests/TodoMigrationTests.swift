// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import XCTest

final class TodoMigrationTests: XCTestCase {
    private var fake: FakeLibrary!
    private let t0 = Date(timeIntervalSince1970: 1_797_586_500)

    override func setUpWithError() throws { fake = try FakeLibrary() }
    override func tearDown() { fake.remove() }

    private func conversations(_ todos: [[String]], mine: [Int]? = nil, from start: Date? = nil) throws -> String {
        let start = start ?? t0
        let f = ConversationFile(transcriptHash: "x", params: .standard, segments: todos.enumerated().map { i, list in
            Conversation(index: i, from: i, to: i + 1, start: 0, end: 60, wallStart: start + Double(i) * 600, wallEnd: start + Double(i) * 600 + 60,
                         summary: ConversationSummary(title: "Talk \(i)", todos: list, mine: mine))
        })
        return String(decoding: try JSONEncoder().encode(f), as: UTF8.self)
    }

    /// The local date `t0` falls on
    private var dayKey: String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: t0)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private func day(_ todos: [DiaryItem], conversations: [ConversationRef] = [0, 1].map { .init(recording: 1, uid: $0) }) throws -> String {
        let f = DayFile(date: dayKey, timeZone: "Europe/Berlin", dayStartHour: 4, signature: "s", status: .diary,
                        conversations: conversations.enumerated().map { i, ref in
                            DayConversation(ref: ref, wallStart: t0 + Double(i) * 600, wallEnd: t0 + Double(i) * 600 + 60)
                        },
                        diary: Diary(todos: todos), model: nil, createdAt: t0)
        return String(decoding: try JSONEncoder().encode(f), as: UTF8.self)
    }

    private func writeDay(_ name: String, _ text: String) throws {
        let dir = fake.folder.appendingPathComponent("days/\(dayKey)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent(name))
    }

    @discardableResult private func migrate(startHour: Int = 4) throws -> TodoMigration.Result? {
        try TodoMigration.run(library: fake.folder, store: TodoStore(library: fake.folder), boundary: DayBoundary(startHour: startHour), by: "mac")
    }

    private func statuses() -> [String: TodoStatus] {
        Dictionary(TodoStore(library: fake.folder).todos.values.map { ($0.text.value, $0.status) }, uniquingKeysWith: { a, _ in a })
    }

    func testOldTicksSurviveTheFirstLaunch() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0 + 9000)])
        try fake.write("segments.json", conversations([["Send the quote", "Buy stamps"], ["Call Tom"]], mine: [0]), id: 1)
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "A", summary: "a", actionItems: ["Send the quote", "Order filters"]), id: 1)
        try fake.write("todos.json", #"{"done":["Send the quote"]}"#, id: 1)
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "B", summary: "b", actionItems: ["Pay the rent", "Water plants"]), id: 2)
        try fake.write("todos.json", #"{"done":["Pay the rent"]}"#, id: 2)

        let result = try migrate()
        XCTAssertEqual(result, .init(todos: 6, unread: []))
        XCTAssertEqual(statuses(), ["Send the quote": .done, "Buy stamps": .open, "Call Tom": .open, "Order filters": .open,
                                    "Pay the rent": .done, "Water plants": .open])
        let store = TodoStore(library: fake.folder)
        let quote = try XCTUnwrap(store.todos(ofRecording: 1).first)
        XCTAssertEqual(quote.origin, .said(.conversation(.init(recording: 1, uid: 0))))
        XCTAssertEqual(quote.mine, true)
        XCTAssertEqual(quote.history.map(\.by), [Todo.summary, "mac"])
        XCTAssertEqual(store.todos(ofRecording: 2).map(\.origin), [.said(.recording(2)), .said(.recording(2))])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fake.folder.appendingPathComponent("1/todos.json").path), "the old file stays")
    }

    func testMigratingAgainChangesNothing() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        try fake.write("segments.json", conversations([["Send the quote"], ["Send the quote"]]), id: 1)
        try fake.write("todos.json", #"{"done":["Send the quote"]}"#, id: 1)
        try migrate()
        let store = TodoStore(library: fake.folder), id = try XCTUnwrap(store.todos.keys.first)
        XCTAssertEqual(store.todos[id]?.mentions.count, 2, "both conversations list it")
        try store.setStatus(id, .open, at: Date(), by: "mac")
        XCTAssertNil(try migrate())
        // Also when the marker got lost
        try FileManager.default.removeItem(at: fake.folder.appendingPathComponent("todos/migration.json"))
        XCTAssertEqual(try migrate()?.todos, 0)
        XCTAssertEqual(TodoStore(library: fake.folder).todos.mapValues(\.status), [id: .open])
    }

    /// A recording's own list, without conversations: every item is a to-do of its own.
    func testTicksOfSimilarItemsStayApart() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "A", summary: "a", actionItems: [
            "Pay invoice 101", "Pay invoice 102", "Send the quote", "Send the quote to Priya", "Call Sam", "Call Sam"]), id: 1)
        try fake.write("todos.json", #"{"done":["Pay invoice 102","Send the quote to Priya"]}"#, id: 1)
        try migrate()
        XCTAssertEqual(TodoStore(library: fake.folder).todos(ofRecording: 1).map { "\($0.text.value) \($0.status.rawValue)" },
                       ["Pay invoice 101 open", "Pay invoice 102 done", "Send the quote open", "Send the quote to Priya done",
                        "Call Sam open", "Call Sam open"])
    }

    func testTheWearersTodoAndAnotherPersonsBecomeTwo() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        var file = try JSONDecoder().decode(ConversationFile.self, from: Data(conversations([["Call Sam"], ["Call Sam"]]).utf8))
        for (i, mine) in [[0], []].enumerated() { file.segments[i].summary?.mine = mine }
        try fake.write("segments.json", String(decoding: JSONEncoder().encode(file), as: UTF8.self), id: 1)
        try fake.write("todos.json", #"{"done":["Call Sam"]}"#, id: 1)
        try migrate()
        let todos = TodoStore(library: fake.folder).todos(ofRecording: 1)
        XCTAssertEqual(todos.map(\.mine), [true, false])
        XCTAssertEqual(todos.map(\.status), [.done, .done], "the tick was on the words of both")
    }

    /// The merged list rewords the conversations' to-dos. Each record is the source of one item at most.
    func testMergedItemsFindTheirConversationsTodoOnce() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        try fake.write("segments.json", conversations([["Send the quote to Priya by Friday", "Pay invoice 101 for the new filters"]]), id: 1)
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "A", summary: "a", actionItems: [
            "Send the quote to Priya", "Send the quote to Priya by Friday", "Pay invoice 102 for the new filters"]), id: 1)
        try fake.write("todos.json", #"{"done":["Send the quote to Priya","Pay invoice 102 for the new filters"]}"#, id: 1)
        try migrate()
        let wanted: [String: TodoStatus] = ["Send the quote to Priya by Friday": .open, "Pay invoice 101 for the new filters": .open,
                                            "Send the quote to Priya": .done, "Pay invoice 102 for the new filters": .done]
        XCTAssertEqual(statuses(), wanted)
        try FileManager.default.removeItem(at: fake.folder.appendingPathComponent("todos/migration.json"))
        XCTAssertEqual(try migrate()?.todos, 0)
        XCTAssertEqual(statuses(), wanted)
    }

    func testDiaryTicksFindTheTodoTheyWereCopiedFrom() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        try fake.write("segments.json", conversations([["Send the quote to Priya by Friday", "Buy stamps"], ["Call Tom"]]), id: 1)
        try writeDay("day.json", day([DiaryItem(text: "Send Priya the quote", refs: [.init(recording: 1, uid: 0)]),
                                      DiaryItem(text: "Send the quote to Priya", refs: [.init(recording: 1, uid: 0)]),
                                      DiaryItem(text: "Something only the diary says", refs: [.init(recording: 1, uid: 1)], mine: true)]))
        try writeDay("todos.json", #"{"done":["Call Tom","Send the quote to Priya","Something only the diary says"]}"#)
        try migrate()
        XCTAssertEqual(statuses(), ["Send the quote to Priya by Friday": .done, "Buy stamps": .open, "Call Tom": .done,
                                    "Something only the diary says": .done])
    }

    /// The iPhone ticks a conversation's to-dos on a day that has no diary and no `day.json`.
    func testTicksOfADayWithoutADiary() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0 - 7 * 86_400)])
        try fake.write("segments.json", conversations([["Send the quote", "Buy stamps"]]), id: 1)
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "B", summary: "b", actionItems: ["Send the quote"]), id: 2)
        try writeDay("todos.json", #"{"done":["Send the quote"]}"#)
        try migrate()
        let store = TodoStore(library: fake.folder)
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.status), [.done, .open])
        XCTAssertEqual(store.todos(ofRecording: 2).map(\.status), [.open])
    }

    /// The night after a day belongs to it until the hour the user's day starts, and no longer.
    func testTicksOfADayWithoutADiaryEndWithTheUsersDay() throws {
        let midnight = Calendar.current.startOfDay(for: t0)
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: midnight + 25 * 3600),
                                          FakeLibrary.entry(3, start: midnight + 27 * 3600)])
        for (id, at) in [(1, t0), (2, midnight + 25 * 3600), (3, midnight + 27 * 3600)] {
            try fake.write("segments.json", conversations([["Send the quote"]], from: at), id: UInt32(id))
        }
        try writeDay("todos.json", #"{"done":["Send the quote"]}"#)
        try migrate(startHour: 2)
        let store = TodoStore(library: fake.folder)
        XCTAssertEqual([1, 2, 3].map { store.todos(ofRecording: $0).map(\.status) }, [[.done], [.done], [.open]])
    }

    /// Two recordings have a to-do with the same words. The diary's one names the recording it comes from.
    func testADiaryTickBelongsToTheRecordingItNames() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0 + 9000)])
        try fake.write("segments.json", conversations([["Call Sam"]]), id: 1)
        try fake.write("segments.json", conversations([["Call Sam tomorrow"]], from: t0 + 9000), id: 2)
        let refs = [ConversationRef(recording: 1, uid: 0), ConversationRef(recording: 2, uid: 0)]
        try writeDay("day.json", day([DiaryItem(text: "Call Sam", refs: [refs[1]])], conversations: refs))
        try writeDay("todos.json", #"{"done":["Call Sam"]}"#)
        try migrate()
        XCTAssertEqual(statuses(), ["Call Sam": .open, "Call Sam tomorrow": .done])
    }

    func testADayWaitsForItsUnreadableRecording() throws {
        for hasDiary in [true, false] {
            fake.remove()
            fake = try FakeLibrary()
            try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0 - 3 * 86_400)])
            try fake.write("segments.json", "{\"segments\":", id: 1)
            try fake.write("segments.json", conversations([["Call Sam"]], from: t0 - 3 * 86_400), id: 2)
            if hasDiary {
                try writeDay("day.json", day([DiaryItem(text: "Send Priya's quote", refs: [.init(recording: 1, uid: 0)])]))
            }
            try writeDay("todos.json", #"{"done":["Send Priya's quote"]}"#)
            XCTAssertEqual(try migrate(), .init(todos: 1, unread: ["1", "days/\(dayKey)"]))

            try fake.write("segments.json", conversations([["Send Priya's quote"]]), id: 1)
            XCTAssertEqual(try migrate(), .init(todos: 1, unread: []))
            XCTAssertEqual(statuses(), ["Send Priya's quote": .done, "Call Sam": .open])
            XCTAssertNil(try migrate())
        }
    }

    /// Half of a recording would turn the merged list's copies into to-dos of their own.
    func testAnUnreadableRecordingWaitsAsAWhole() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        try fake.write("segments.json", "{\"segments\":", id: 1)
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "A", summary: "a", actionItems: ["Send the quote"]), id: 1)
        try fake.write("todos.json", #"{"done":["Send the quote"]}"#, id: 1)
        XCTAssertEqual(try migrate(), .init(todos: 0, unread: ["1"]))
        try fake.write("segments.json", conversations([["Send the quote to Priya"]]), id: 1)
        try migrate()
        XCTAssertEqual(statuses(), ["Send the quote to Priya": .done])
    }

    func testAnUnreadableFileIsTriedAgainAndTheRestIsNot() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0 + 9000)])
        try fake.write("segments.json", conversations([["Send the quote"]]), id: 1)
        try fake.write("todos.json", "{\"done\":", id: 1)
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "B", summary: "b", actionItems: ["Pay the rent"]), id: 2)
        XCTAssertEqual(try migrate(), .init(todos: 1, unread: ["1"]))
        XCTAssertEqual(try migrate()?.unread, ["1"])

        try fake.write("todos.json", #"{"done":["Send the quote"]}"#, id: 1)
        try fake.write("todos.json", #"{"done":["Pay the rent"]}"#, id: 2)
        XCTAssertEqual(try migrate(), .init(todos: 1, unread: []))
        XCTAssertEqual(statuses(), ["Send the quote": .done, "Pay the rent": .open])
        XCTAssertNil(try migrate())
    }

    func testAnUnreadableIndexStopsTheMigration() throws {
        try fake.write("index.json", "[{")
        XCTAssertThrowsError(try migrate())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.folder.appendingPathComponent("todos/migration.json").path))
    }

    func testAnEmptyLibraryIsDoneAtOnce() throws {
        XCTAssertEqual(try migrate(), .init(todos: 0, unread: []))
        XCTAssertNil(try migrate())
    }
}
