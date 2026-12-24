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

        // Whose the reworded one is, nobody knows.
        try FileManager.default.removeItem(at: fake.folder.appendingPathComponent("todos"))
        try fake.write("todos.json", #"{"done":["Call Sam tomorrow"]}"#, id: 1)
        try migrate()
        XCTAssertEqual(statuses(), ["Call Sam": .open, "Call Sam tomorrow": .done])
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

    /// Several records are similar to a reworded item. The closest one counts, and between two equally close ones nobody knows.
    func testARewordedItemBelongsToTheClosestTodo() throws {
        let alex = "Email the contract to Alex", jamie = "Email the contract to Jamie"
        let cases: [(items: [String], ticked: String, done: [String])] = [
            (["Email the contract to Jamie tomorrow"], "Email the contract to Jamie tomorrow", [jamie]),
            (["Email the contract"], "Email the contract", ["Email the contract"]),
            // The order of the items doesn't matter, and an item whose to-do is taken doesn't get the next best one
            (["Email contract to Jamie", "Email the contract to Jamie tomorrow"], "Email the contract to Jamie tomorrow", [jamie]),
            (["Email contract to Jamie", "Email the contract to Jamie tomorrow"], "Email contract to Jamie", ["Email contract to Jamie"]),
            ([jamie, "Email the contract to Jamie tomorrow"], "Email the contract to Jamie tomorrow", ["Email the contract to Jamie tomorrow"]),
        ]
        for c in cases {
            fake.remove()
            fake = try FakeLibrary()
            try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
            try fake.write("segments.json", conversations([[alex], [jamie]]), id: 1)
            try fake.writeJSON("summary.json", FakeLibrary.summary(title: "A", summary: "a", actionItems: c.items), id: 1)
            try fake.write("todos.json", String(decoding: JSONEncoder().encode(["done": [c.ticked]]), as: UTF8.self), id: 1)
            try migrate()
            XCTAssertEqual(statuses().filter { $0.value == .done }.map(\.key), c.done, "\(c.items)")
        }
    }

    /// A later summary left out what the user had ticked. The tick stays, and a second run neither repeats it nor redoes it.
    func testATickWithoutAnItemBecomesATodo() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0 + 9000)])
        try fake.write("segments.json", conversations([["Send the quote to Priya by Friday"], ["Buy stamps"]]), id: 1)
        try fake.write("todos.json", #"{"done":["Call Tom","Send the quote to Priya"]}"#, id: 1)
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "B", summary: "b", actionItems: ["Water plants"]), id: 2)
        try fake.write("todos.json", #"{"done":["Pay the rent"]}"#, id: 2)
        try migrate()
        let wanted: [String: TodoStatus] = ["Send the quote to Priya by Friday": .done, "Buy stamps": .open, "Call Tom": .done,
                                            "Water plants": .open, "Pay the rent": .done]
        XCTAssertEqual(statuses(), wanted)
        let store = TodoStore(library: fake.folder)
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.text.value), ["Send the quote to Priya by Friday", "Buy stamps", "Call Tom"])
        for t in store.todos.values where t.status == .done { try store.setStatus(t.id, .open, at: Date(), by: "mac") }
        try FileManager.default.removeItem(at: fake.folder.appendingPathComponent("todos/migration.json"))
        XCTAssertEqual(try migrate()?.todos, 0)
        XCTAssertEqual(statuses(), wanted.mapValues { _ in .open })
    }

    /// Both to-dos were ticked, and a later summary kept one of them or only reworded it.
    func testALostTickIsNotTakenForAnotherTick() throws {
        let alex = "Email the contract to Alex", jamie = "Email the contract to Jamie", kim = "Email the contract to Kim"
        let friday = "Email the contract to Alex by Friday"
        let cases: [(kept: [String], ticked: [String], wanted: [String: TodoStatus])] = [
            ([alex], [alex, jamie], [alex: .done, jamie: .done]),
            ([alex, kim], [alex, jamie], [alex: .done, kim: .open, jamie: .done]),
            ([friday], [alex], [friday: .done]),
        ]
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        for ofDay in [false, true] {
            for (kept, ticked, wanted) in cases {
                for hasConversations in [true, false] where hasConversations || !ofDay {
                    try? FileManager.default.removeItem(at: fake.folder.appendingPathComponent("todos"))
                    try? FileManager.default.removeItem(at: fake.folder.appendingPathComponent("1"))
                    let ticks = String(decoding: try JSONEncoder().encode(["done": ticked]), as: UTF8.self)
                    if hasConversations { try fake.write("segments.json", conversations([kept]), id: 1) }
                    try fake.writeJSON("summary.json", FakeLibrary.summary(title: "A", summary: "a", actionItems: kept), id: 1)
                    if ofDay { try writeDay("todos.json", ticks) } else { try fake.write("todos.json", ticks, id: 1) }
                    try migrate()
                    XCTAssertEqual(statuses(), wanted, "\(kept) \(ofDay) \(hasConversations)")
                    try FileManager.default.removeItem(at: fake.folder.appendingPathComponent("todos/migration.json"))
                    XCTAssertEqual(try migrate()?.todos, 0)
                }
            }
        }
    }

    /// The merged list splits one to-do of a conversation. The user reopened it before a second run.
    func testASplitItemKeepsItsSourceInASecondRun() throws {
        let alex = "Email the contract to Alex", jamie = "Email the contract to Jamie"
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        try fake.write("segments.json", conversations([["Email the contract"]]), id: 1)
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "A", summary: "a", actionItems: [alex, jamie]), id: 1)
        try fake.write("todos.json", String(decoding: JSONEncoder().encode(["done": [alex]]), as: UTF8.self), id: 1)
        try migrate()
        XCTAssertEqual(statuses(), ["Email the contract": .done, jamie: .open])
        let store = TodoStore(library: fake.folder)
        try store.setStatus(XCTUnwrap(store.todos.values.first { $0.status == .done }).id, .open, at: Date(), by: "mac")
        try FileManager.default.removeItem(at: fake.folder.appendingPathComponent("todos/migration.json"))
        XCTAssertEqual(try migrate()?.todos, 0)
        XCTAssertEqual(statuses(), ["Email the contract": .open, jamie: .open])
    }

    /// Two recordings of a day have the same to-do. A reworded tick belongs to the first one.
    func testARewordedTickFindsATodoThatTwoRecordingsShare() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0 + 3600)])
        try fake.write("segments.json", conversations([["Call Sam"]]), id: 1)
        try fake.write("segments.json", conversations([["Call Sam"]], from: t0 + 3600), id: 2)
        try writeDay("todos.json", #"{"done":["Call Sam tomorrow"]}"#)
        try migrate()
        let store = TodoStore(library: fake.folder)
        XCTAssertEqual([1, 2].map { store.todos(ofRecording: $0).map { "\($0.text.value) \($0.status.rawValue)" } }, [["Call Sam done"], ["Call Sam open"]])
    }

    /// The iPhone ticked a row of a day, and maybe the same words in the recording's own list. Later summaries left it out.
    func testADayTickWithoutAnItemBecomesOneTodo() throws {
        for (hasDay, isInRecording, hasTodos) in [(true, false, true), (true, true, true), (false, false, true), (false, true, true), (false, false, false)] {
            fake.remove()
            fake = try FakeLibrary()
            try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
            try fake.write("segments.json", conversations(hasTodos ? [["Send the quote to Priya by Friday"], ["Buy stamps"]] : [[]]), id: 1)
            if hasDay { try writeDay("day.json", day([])) }
            // Two rewordings of one to-do. It belongs to one of them, in a second run as well.
            try writeDay("todos.json", #"{"done":["Call Tom","Send the quote to Priya on Monday","Send the quote to Priya on Tuesday"]}"#)
            if isInRecording { try fake.write("todos.json", #"{"done":["Call Tom"]}"#, id: 1) }
            try migrate()
            var wanted: [String: TodoStatus] = ["Call Tom": .done, "Send the quote to Priya on Monday": .done, "Send the quote to Priya on Tuesday": .done]
            if hasTodos {
                wanted["Send the quote to Priya on Monday"] = nil
                wanted["Send the quote to Priya by Friday"] = .done
                wanted["Buy stamps"] = .open
            }
            let name = "\(hasDay) \(isInRecording) \(hasTodos)"
            XCTAssertEqual(statuses(), wanted, name)
            XCTAssertEqual(TodoStore(library: fake.folder).todos.count, wanted.count, name)
            try FileManager.default.removeItem(at: fake.folder.appendingPathComponent("todos/migration.json"))
            XCTAssertEqual(try migrate()?.todos, 0, name)
        }
    }

    /// The to-do goes to the day's first conversation, but its words may be those of a recording that is private.
    func testADayTickMayHaveTheWordsOfAnyRecordingItCameFrom() throws {
        let refs = [ConversationRef(recording: 1, uid: 0), ConversationRef(recording: 2, uid: 0)]
        for items in [[], [DiaryItem(text: "Call the clinic", refs: refs)], [DiaryItem(text: "Call the clinic", refs: [])]] {
            fake.remove()
            fake = try FakeLibrary()
            try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0 + 600)])
            for id in [1, 2] as [UInt32] { try fake.write("segments.json", conversations([[]]), id: id) }
            try writeDay("day.json", day(items, conversations: refs))
            try writeDay("todos.json", #"{"done":["Call the clinic"]}"#)
            try migrate()
            func seen() -> [String] { TodoStore(library: fake.folder).todos(ofRecording: 1, gate: ModelGate(sendsTextOffDevice: true)).map(\.line) }
            XCTAssertEqual(seen(), ["Call the clinic"], "\(items)")
            var file = try XCTUnwrap(ConversationFile.load(fake.folder.appendingPathComponent("2/segments.json")))
            file.segments[0].label = AppliedLabel(.private, source: .manual, at: t0, by: "mac")
            try fake.write("segments.json", String(decoding: try file.encoded(), as: UTF8.self), id: 2)
            XCTAssertEqual(seen(), [], "\(items)")
        }
    }

    /// Nothing is left that could say where the to-do came from.
    func testADayTickWithoutAConversationStaysInItsFile() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0 - 3 * 86_400)])
        try fake.write("segments.json", conversations([["Call Sam"]], from: t0 - 3 * 86_400), id: 1)
        try writeDay("todos.json", #"{"done":["Call Tom"]}"#)
        XCTAssertEqual(try migrate(), .init(todos: 1, unread: []))
        XCTAssertEqual(statuses(), ["Call Sam": .open])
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

    /// Without all its sources a tick could end up in a public recording only.
    func testADamagedDayWaits() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0)])
        for id in [1, 2] as [UInt32] { try fake.write("segments.json", conversations([[]]), id: id) }
        let refs = [1, 2].map { ConversationRef(recording: $0, uid: 0) }
        let whole = try day([DiaryItem(text: "Call the clinic", refs: refs)], conversations: refs)
        try writeDay("todos.json", #"{"done":["Call the clinic"]}"#)
        for damaged in [whole.replacingOccurrences(of: #""refs":["1#0""#, with: #""refs":["x""#),
                        whole.replacingOccurrences(of: #""ref":"1#0""#, with: #""ref":"x""#)] {
            XCTAssertNotEqual(damaged, whole)
            try writeDay("day.json", damaged)
            XCTAssertEqual(try migrate(), .init(todos: 0, unread: ["days/\(dayKey)"]))
        }
        try writeDay("day.json", whole)
        XCTAssertEqual(try migrate(), .init(todos: 1, unread: []))
        XCTAssertEqual(statuses(), ["Call the clinic": .done])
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

    // MARK: What the screens list meanwhile

    private func kept(_ id: UInt32) -> (conversations: [Conversation], actionItems: [String]) {
        let folder = fake.folder.appendingPathComponent(String(id))
        return (ConversationFile.read(folder.appendingPathComponent("segments.json"))?.segments ?? [],
                RecordingLibrary(folder: fake.folder).summary(id).value?.actionItems ?? [])
    }

    private func migrated() -> TodoStore {
        let store = TodoStore(library: fake.folder)
        _ = try? TodoMigration.run(library: fake.folder, store: store, boundary: DayBoundary(startHour: 4), by: "mac")
        return store
    }

    private func rows(_ list: [ListedTodo]) -> [String] { list.map { "\($0.record == nil ? "-" : "[]") \($0.line)" } }

    func testARecordingWithoutRecordsListsWhatItsSummariesKept() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0 + 9000)])
        try fake.write("segments.json", conversations([["Call Tom", "Send the quote"], ["Buy stamps"]], mine: [1]), id: 1)
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "A", summary: "a", actionItems: ["Send quote", "Order filters"]), id: 1)
        try fake.write("todos.json", "{\"done\":", id: 1)
        try fake.write("segments.json", conversations([["Pay the rent"]], from: t0 + 9000), id: 2)
        let store = migrated(), places = [0, 1].map { TodoPlace.conversation(.init(recording: 1, uid: $0)) }
        let list = store.listed(ofRecording: 1, kept: kept)
        XCTAssertEqual(rows(list), ["- Call Tom", "- Send the quote", "- Buy stamps", "- Order filters"])
        XCTAssertEqual(Set(list.map(\.id)).count, 4)
        XCTAssertNil(list.doneCount)
        XCTAssertEqual(rows(store.listed(in: places, cap: 2, kept: kept)), ["- Send the quote", "- Call Tom"])
        XCTAssertEqual(rows(store.listed(ofRecording: 2, kept: kept)), ["[] Pay the rent"])
        XCTAssertEqual(rows(store.listed(in: [places[1], .conversation(.init(recording: 2, uid: 0))], kept: kept)), ["[] Pay the rent", "- Buy stamps"])

        try store.reconcile([TodoReport(text: "Buy stamps")], from: .init(place: places[1], at: t0 + 600, conversations: [0, 1]))
        XCTAssertEqual(rows(store.listed(ofRecording: 1, kept: kept)), ["[] Buy stamps", "- Call Tom", "- Send the quote", "- Order filters"])
        XCTAssertEqual(store.openCount(ofRecording: 1, kept: kept), 4)
        try store.setStatus(XCTUnwrap(store.todos(in: [places[1]]).first).id, .done, by: "mac")
        XCTAssertEqual(store.openCount(ofRecording: 1, kept: kept), 3)

        try fake.write("segments.json", conversations([["Call Tom"], ["Buy stamps"]]), id: 1)
        XCTAssertEqual(rows(store.listed(ofRecording: 1, kept: kept)), ["[] Buy stamps", "- Call Tom", "- Send quote", "- Order filters"])
        XCTAssertEqual(store.openCount(ofRecording: 1, kept: kept), 3)
        XCTAssertEqual(store.openCount(ofRecording: 2, kept: kept), 1)
    }

    func testATodoWithADamagedRecordStaysInItsConversation() throws {
        let alex = "Email the contract to Alex", jamie = "Email the contract to Jamie"
        // The similar to-do is one of the merged list, or of another conversation
        for (talks, merged) in [([[alex]], [alex, jamie]), ([[alex], [jamie]], ["Email the contract to both"])] {
            fake.remove()
            fake = try FakeLibrary()
            try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
            try fake.write("segments.json", conversations(talks), id: 1)
            try fake.writeJSON("summary.json", FakeLibrary.summary(title: "A", summary: "a", actionItems: merged), id: 1)
            let id = try XCTUnwrap(migrated().todos.values.first { $0.text.value == alex }).id
            try fake.write("todos/\(id.rawValue).json", "{")
            XCTAssertEqual(rows(migrated().listed(in: [.conversation(.init(recording: 1, uid: 0))], kept: kept)), ["- \(alex)"])
        }
    }

    func testADayWhoseTicksAreMissingCannotBeTicked() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        try fake.write("segments.json", conversations([["Send the quote"]]), id: 1)
        try writeDay("todos.json", "{\"done\":")
        let store = migrated(), places = [TodoPlace.conversation(.init(recording: 1, uid: 0))]
        XCTAssertEqual(rows(store.listed(in: places, day: dayKey, kept: kept)), ["- Send the quote"])
        XCTAssertEqual(rows(store.listed(in: places, day: "2026-01-01", kept: kept)), ["[] Send the quote"])
        XCTAssertEqual(rows(store.listed(ofRecording: 1, kept: kept)), ["[] Send the quote"])
    }

    func testAnUnreadableLibraryListsWhatTheSummariesKept() throws {
        try fake.write("index.json", "[{")
        try fake.write("segments.json", conversations([["Send the quote"]]), id: 1)
        XCTAssertEqual(rows(migrated().listed(ofRecording: 1, kept: kept)), ["- Send the quote"])
    }

    /// The migration was done long ago. Now the folder with its records can't be listed.
    func testAnUnreadableFolderListsWhatTheSummariesKept() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        try fake.write("segments.json", conversations([["Send the quote"]]), id: 1)
        try migrate()
        let folder = fake.folder.appendingPathComponent(TodoStore.folderName).path
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        XCTAssertEqual(rows(migrated().listed(ofRecording: 1, kept: kept)), ["- Send the quote"])
    }

    func testAnUnreadableRecordIsListedFromTheSummary() throws {
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0)])
        try fake.write("segments.json", conversations([["Send the quote", "Buy stamps"]]), id: 1)
        try migrate()
        let lost = try XCTUnwrap(TodoStore(library: fake.folder).todos.values.first { $0.text.value == "Buy stamps" })
        try Data("{".utf8).write(to: fake.folder.appendingPathComponent("todos/\(lost.id).json"))
        XCTAssertEqual(rows(migrated().listed(ofRecording: 1, kept: kept)), ["[] Send the quote", "- Buy stamps"])
    }
}
