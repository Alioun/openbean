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

    /// A day written before a new cut still names the old conversation, whose to-dos wait there for the new summary.
    func testAConversationThatIsGoneKeepsItsPlace() {
        var c = Conversation(index: 0, from: 0, to: 1, start: 0, end: 1, wallStart: t0, wallEnd: t0 + 1, summary: ConversationSummary(title: "Talk"))
        c.kind = "conversation"
        XCTAssertEqual([c].todoPlaces(of: 1, only: 7), [place(7)])
        XCTAssertEqual([c].todoPlaces(of: 1), [place(0)])
        // A few private words get no summary, so the recording may hold their to-do
        var short = Conversation(index: 1, uid: 1, from: 1, to: 2, start: 2, end: 3, wallStart: t0 + 2, wallEnd: t0 + 3)
        short.kind = "fragment"
        XCTAssertEqual([c, short].todoPlaces(of: 1), [place(0), place(1)])
        short.label = AppliedLabel(.private, source: .manual, at: t0, by: "mac")
        XCTAssertEqual([c, short].todoPlaces(of: 1), [place(0), place(1), .recording(1)])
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

    // MARK: Private to-dos

    /// Recording 1 holds conversation 0 (work) and 1 (private).
    @discardableResult
    private func writeSegments(_ id: UInt32 = 1, _ change: (inout ConversationFile) -> Void = { _ in }) throws -> ConversationFile {
        let lines = [0.0, 1000].map { ConversationFile.Line(start: $0, end: $0 + 8, text: "words") }
        var f = ConversationFile.build(lines, recordingStart: t0, wallApprox: false)
        for i in f.segments.indices { f.segments[i].kind = "conversation" }
        f.segments[0].label = AppliedLabel(.work, source: .summarizer, at: t0, by: "m")
        f.segments[1].label = AppliedLabel(.private, source: .manual, at: t0, by: "mac")
        change(&f)
        try fake.write("segments.json", String(decoding: try f.encoded(), as: UTF8.self), id: id)
        return f
    }

    private func offered(_ store: TodoStore, offDevice: Bool = true, toPrivate: Bool = true, by place: TodoPlace? = nil) -> [String] {
        let source = TodoMatching.Source(place: place ?? .conversation(ConversationRef(recording: 9, uid: 0)), at: t0 + 7200, conversations: [0, 1])
        return store.candidates(for: source, isPrivate: toPrivate, gate: ModelGate(sendsTextOffDevice: offDevice)).map(\.text.value).sorted()
    }

    func testAModelOutsideTheDeviceGetsNoPrivateTodo() throws {
        try writeSegments()
        try fake.write("transcript.json", "[]", id: 2)
        let store = TodoStore(library: fake.folder)
        var both = todo(TodoID("ob-cccccc")!, "Both", place(0))
        both.add(TodoMention(place: place(1), at: t0 + 600, position: 0))
        try store.apply(TodoChange(saved: [todo(a, "Work", place(0)), todo(b, "Private", place(1)), both,
                                           todo(TodoID("ob-dddddd")!, "Whole recording", .recording(1)),
                                           todo(TodoID("ob-eeeeee")!, "Gone after a new cut", place(7)),
                                           todo(TodoID("ob-ffffff")!, "Other recording", .recording(2))]))
        XCTAssertEqual(offered(store), ["Other recording", "Work"])
        for offDevice in [true, false] {
            for toPrivate in [true, false] {
                XCTAssertEqual(offered(store, offDevice: offDevice, toPrivate: toPrivate), ["Other recording", "Work"],
                               "what another summary repeats is public when that conversation is")
            }
        }
        XCTAssertEqual(offered(store, offDevice: false, by: place(1)), ["Both", "Other recording", "Private", "Whole recording", "Work"],
                       "its own, and the recording's, which has no other private part")
        XCTAssertEqual(offered(store, by: place(1)), ["Other recording", "Work"])

        try writeSegments { $0.segments[1].label = AppliedLabel(.work, source: .manual, at: self.t0 + 9, by: "mac") }
        XCTAssertEqual(offered(store).count, 6)
        try fake.write("segments.json", "{ broken", id: 1)
        XCTAssertEqual(offered(store), ["Other recording"])
        for (id, name) in [(1, "segments.json"), (2, "transcript.json")] {
            try FileManager.default.removeItem(at: fake.folder.appendingPathComponent("\(id)/\(name)"))
        }
        XCTAssertEqual(offered(store), [], "deleted, and the app created the empty folders again")
    }

    /// Nobody can tell what the conversations of a missing recording were.
    func testATodoOfARecordingWhoseFolderIsGoneIsPrivate() throws {
        let store = TodoStore(library: fake.folder), other = todo(b, "Conversation", .conversation(ConversationRef(recording: 3, uid: 0)))
        try store.apply(TodoChange(saved: [todo(a, "Recording", .recording(3)), other]))
        XCTAssertEqual(offered(store), [])
        XCTAssertEqual(offered(store, offDevice: false), [])
        try fake.write("transcript.json", "[]", id: 3)
        XCTAssertEqual(offered(store), ["Conversation", "Recording"], "it was never cut")
    }

    func testDeletingARecordingThatWasNeverCutLeavesItsTodosPublic() throws {
        try writeSegments()
        let store = TodoStore(library: fake.folder)
        var t = todo(a, "Send the quote", place(0))
        t.add(TodoMention(place: .recording(3), at: t0 + 900, position: 0))
        try store.apply(TodoChange(saved: [t]))
        try fake.write("transcript.json", "[]", id: 3)
        try store.willDelete(3)
        try store.forget(3)
        XCTAssertEqual(offered(store), ["Send the quote"])
    }

    /// A record two conversations share has one text, and that may be the private one's.
    /// What a local model writes from a public conversation counts as public, so it doesn't get that to-do either.
    func testASummaryHasNoTodoSharedWithAPrivateConversation() throws {
        try writeSegments()
        let store = TodoStore(library: fake.folder)
        var both = todo(b, "Private wording", place(1))
        both.add(TodoMention(place: place(0), at: t0, position: 1))
        let s = ConversationSummary(title: "Work", todos: ["Kept as it was", "Private wording"])
        func sent(_ uid: Int = 0, offDevice: Bool) -> [String] {
            store.summary(s, of: ConversationRef(recording: 1, uid: uid), gate: ModelGate(sendsTextOffDevice: offDevice)).todos
        }
        func assertSent(_ expected: [String], _ message: String = "") {
            for offDevice in [true, false] { XCTAssertEqual(sent(offDevice: offDevice), expected, message) }
        }

        assertSent([], "nobody can tell where a saved line without a record came from")
        try store.apply(TodoChange(saved: [todo(a, "Work", place(0))]))
        assertSent(["Work"])
        try store.apply(TodoChange(saved: [both]))
        assertSent(["Work"])
        XCTAssertEqual(sent(1, offDevice: false), ["Private wording"], "a private conversation's own summary, on the device")
        XCTAssertEqual(sent(1, offDevice: true), [])
    }

    /// The user can make a private conversation public while the others stay private. So a local model gets its to-dos only
    /// when no other private words can be in them, whether it writes the summary, merges summaries or writes the diary.
    func testAPrivateConversationReadsItsTodosWhenNoOtherPartIsPrivate() throws {
        let store = TodoStore(library: fake.folder), local = ModelGate(sendsTextOffDevice: false)
        func reads(_ t: Todo, _ message: String, _ expected: Bool, _ line: UInt = #line) throws {
            try store.apply(TodoChange(saved: [t]))
            let source = TodoMatching.Source(place: place(0), at: t0, conversations: [0, 1])
            XCTAssertEqual(!store.candidates(for: source, isPrivate: true, gate: local).isEmpty, expected, message, line: line)
            let s = store.summary(ConversationSummary(title: "Clinic", todos: ["Saved line"]), of: ConversationRef(recording: 1, uid: 0), gate: local)
            XCTAssertEqual(s.todos, expected ? [t.line] : [], message, line: line)
        }
        func said(_ words: [ClosedRange<Double>]?) -> Todo {
            var t = todo(a, "Call the clinic", place(0))
            t.mentions[0].words = words
            return t
        }
        var file = try writeSegments { for i in 0...1 { $0.segments[i].label = AppliedLabel(.private, source: .manual, at: self.t0, by: "mac") } }
        let mine = file.segments[0].span, other = file.segments[1].span
        try reads(said([mine]), "a new transcript can have moved the words", false)
        try reads(said(nil), "nobody can tell which words", false)
        var t = said([mine])
        t.add(TodoMention(place: place(1), at: t0, position: 0))
        try reads(t, "the other one lists it too", false)

        file = try writeSegments { $0.segments[0].label = AppliedLabel(.private, source: .manual, at: self.t0, by: "mac"); $0.segments[1].label = nil }
        try reads(said([mine, other]), "the other one is public", true)
        try reads(said(nil), "no other private part", true)
        t = said([mine])
        t.formerly = [1]
        try reads(t, "an earlier wording is its own", true)
        for uid in [7, 0] {
            file.unheard = [file.segments[1]]
            file.unheard[0].uid = uid
            try fake.write("segments.json", String(decoding: file.encoded(), as: UTF8.self), id: 1)
            try reads(said([mine]), "private words that no conversation has now, also of the same number", false)
        }
    }

    /// A new transcript moves the last words of a private conversation by a second. They become a conversation of their own that
    /// is too short for a summary, so the first one must neither read their to-do nor take it away.
    func testATodoWhoseWordsMovedStaysWithThem() throws {
        let long = ConversationFile.Line(start: 0, end: 60, text: String(repeating: "We discussed our visit. ", count: 20))
        func build(_ start: Double, _ old: ConversationFile? = nil) -> ConversationFile {
            .build([long, .init(start: start, end: start + 2, text: "Call the clinic")], recordingStart: t0, wallApprox: false, previous: old)
        }
        let store = TodoStore(library: fake.folder)
        var file = build(179)
        XCTAssertTrue(file.setLabel(0, .private, by: "mac"))
        try store.reconcile([TodoReport(text: "Call the clinic")], from: .init(file.segments[0], of: 1, in: file))
        file.segments[0].kind = "conversation"
        file.segments[0].summary = ConversationSummary(title: "Visit")
        file = build(182, file)
        XCTAssertEqual(file.segments.map(\.isPrivate), [true, true])
        try fake.write("segments.json", String(decoding: file.encoded(), as: UTF8.self), id: 1)
        let first = TodoMatching.Source(file.segments[0], of: 1, in: file)
        XCTAssertEqual(store.candidates(for: first, isPrivate: true, gate: ModelGate(sendsTextOffDevice: false)), [])
        try store.reconcile([], from: first)
        file.segments[0].summary = ConversationSummary(title: "Visit")
        try store.reconcile([], from: .init(file.segments[1], of: 1, in: file, isWritten: false))
        XCTAssertEqual(store.todos(ofRecording: 1).map(\.text.value), ["Call the clinic"])
    }

    /// The same for the summary of a whole recording, written without the private conversations
    func testARecordingSummaryKeepsAPrivateTodoWhoseWordsMoved() throws {
        func cut(_ start: Double?, _ old: ConversationFile? = nil) -> ConversationFile {
            .build([(start, "Call the clinic"), (500, "Something private"), (1000, "A meeting without tasks")].compactMap { start, text in
                start.map { .init(start: $0, end: $0 + 2, text: text) }
            },
                   recordingStart: t0, wallApprox: false, previous: old)
        }
        let store = TodoStore(library: fake.folder)
        var file = cut(10)
        func summarize(_ reports: [TodoReport]) throws {
            try store.reconcile(reports, from: .init(recording: 1, at: t0, in: file, leftOut: ModelGate.mcpClient.leftOut(of: file), knowsRest: true))
        }
        XCTAssertTrue(file.setLabel(1, .private, by: "mac"))
        try summarize([TodoReport(text: "Call the clinic")])
        file = cut(13, file)
        XCTAssertTrue(file.setLabel(file.segments[0].uid, .private, by: "mac"))
        try summarize([])
        XCTAssertEqual(store.todos.values.map(\.text.value), ["Call the clinic"])
        file = cut(nil, file)
        try summarize([])
        XCTAssertEqual(store.todos.values.map(\.text.value), ["Call the clinic"], "the third transcript has lost the moved words")
    }

    /// A long talk is cut in two, and the second half is private. The words of the first half end right before it.
    func testNewWordingsBesideAPrivateConversationDontPileUp() throws {
        let store = TodoStore(library: fake.folder)
        var file = ConversationFile.build((0..<300).map { .init(start: Double($0 * 10), end: Double($0 * 10 + 10), text: "words") }, recordingStart: t0, wallApprox: false)
        XCTAssertEqual(file.segments.count, 2)
        XCTAssertTrue(file.setLabel(1, .private, by: "mac"))
        for text in ["Call the clinic", "Order new tyres", "Send Bob the plan", "Book a room"] {
            try store.reconcile([TodoReport(text: text)], from: .init(file.segments[0], of: 1, in: file))
            XCTAssertEqual(store.todos.values.map(\.text.value), [text])
        }
    }

    /// Two conversations asked for the same thing, and the other one is private. A new summary of the first one asks for
    /// something that only sounds alike, so it gets a to-do of its own.
    func testASummaryDoesntRewordATodoThatAPrivateConversationSharesWithIt() throws {
        let alice = "Send the signed consent form to Alice", bob = "Send the signed consent form to Bob"
        for (recording, isPrivate) in [(1 as UInt32, true), (1, false), (2, false)] {
            let fake = try FakeLibrary(), store = TodoStore(library: fake.folder)
            defer { fake.remove() }
            var files: [UInt32: ConversationFile] = [:]
            for id in [1, recording] {
                files[id] = .build([0.0, 1000].map { .init(start: $0, end: $0 + 8, text: "words") }, recordingStart: t0, wallApprox: false)
            }
            if isPrivate { XCTAssertTrue(files[1]!.setLabel(0, .private, by: "mac")) }
            XCTAssertTrue(files[recording]!.setLabel(1, .private, by: "mac"))
            for (id, file) in files { try fake.write("segments.json", String(decoding: file.encoded(), as: UTF8.self), id: id) }
            let first = TodoMatching.Source(files[1]!.segments[0], of: 1, in: files[1]!)
            let other = TodoMatching.Source(files[recording]!.segments[1], of: recording, in: files[recording]!)
            for source in [first, other] { try store.reconcile([TodoReport(text: alice)], from: source) }
            XCTAssertEqual(store.todos.values.map(\.mentions.count), [2])

            try store.reconcile([TodoReport(text: bob)], from: first)
            XCTAssertEqual(store.todos(in: [first.place]).map(\.text.value), [bob])
            XCTAssertEqual(store.todos(in: [other.place]).map(\.text.value), [alice])
        }
    }

    /// Goes through every way in which a private conversation and something public can ask for the same thing before the summary of
    /// one side changes it. That side then has the change, and the other one has what it had.
    func testNeitherSideOfPrivacyChangesTheOther() throws {
        typealias Ask = (text: String, mine: Bool, owner: String?, due: CalendarDay?)
        enum Other: CaseIterable { case conversation, otherRecording, wholeRecording }
        let friday = CalendarDay("2027-01-08")!, next = CalendarDay("2027-01-15")!
        let named: Ask = ("Send the signed form to Alice", false, "Alice", friday), wearers: Ask = (named.text, true, nil, friday)
        let changes: [(Ask, Ask)] = [(named, ("Send the signed form to Bob", false, "Alice", friday)), (named, (named.text, false, "Bob", friday)),
                                     (named, (named.text, false, "Alice", next)), (wearers, (named.text, false, nil, friday)),
                                     ((named.text, false, nil, friday), wearers)]
        var count = 0
        for other in Other.allCases { for hiddenChanges in [true, false] { for hiddenFirst in [true, false] { for isLater in [true, false] {
            for labelledFirst in [true, false] { for isNew in [true, false] { for sendsID in [true, false] { for isLost in [true, false] { for (n, (before, change)) in changes.enumerated() {
                // A recording's summary leaves out only what is private already. One that points to another place's to-do in other words
                // means the same thing.
                if other == .wholeRecording, !labelledFirst, isNew || hiddenFirst { continue }
                if isNew, sendsID, n == 0 { continue }
                if isLost, other == .otherRecording { continue }
                // Without a private side there is nothing to keep apart yet.
                if isNew, hiddenChanges != !hiddenFirst { continue }
                count += 1
                let fake = try FakeLibrary(), store = TodoStore(library: fake.folder)
                defer { fake.remove() }
                let hiddenID: UInt32 = 1, publicID: UInt32 = other == .otherRecording ? 2 : 1
                var files: [UInt32: ConversationFile] = [:]
                for id in [hiddenID, publicID] {
                    let day = id == 1 ? isLater ? 1.0 : 0 : isLater ? 0 : 1
                    files[id] = .build([0.0, 1000].map { .init(start: $0, end: $0 + 8, text: "words") }, recordingStart: t0 + day * 86_400, wallApprox: false)
                }
                /// A new transcript without the private words, or one that has them again
                func hear(hidden: Bool) throws {
                    guard isLost, files[hiddenID]!.holdsPrivate else { return }
                    let lines = [0.0, 1000].filter { hidden || $0 == (isLater ? 0 : 1000) }.map { ConversationFile.Line(start: $0, end: $0 + 8, text: "words") }
                    files[hiddenID] = .build(lines, recordingStart: t0 + (isLater ? 86_400 : 0), wallApprox: false, previous: files[hiddenID])
                    XCTAssertEqual(files[hiddenID]!.unheard.count, hidden ? 0 : 1)
                    try fake.write("segments.json", String(decoding: files[hiddenID]!.encoded(), as: UTF8.self), id: hiddenID)
                }
                func label() throws {
                    XCTAssertTrue(files[hiddenID]!.setLabel(isLater ? 1 : 0, .private, by: "mac"))
                    for (id, file) in files { try fake.write("segments.json", String(decoding: file.encoded(), as: UTF8.self), id: id) }
                }
                func source(hidden: Bool) -> TodoMatching.Source {
                    let id = hidden ? hiddenID : publicID, file = files[id]!
                    if !hidden, other == .wholeRecording {
                        return .init(recording: 1, at: t0, in: file, leftOut: ModelGate.mcpClient.leftOut(of: file), knowsRest: true)
                    }
                    return .init(file.segments.count == 1 ? file.segments[0] : file.segments[hidden == isLater ? 1 : 0], of: id, in: file)
                }
                func summarize(hidden: Bool, _ ask: Ask, id: TodoID? = nil) throws {
                    try hear(hidden: hidden)
                    let from = source(hidden: hidden)
                    try store.reconcile([TodoReport(id: id, text: ask.text, mine: ask.mine, owner: ask.owner, due: ask.due)], from: from)
                    guard let uid = from.place.conversation?.uid, let i = files[from.place.recording]!.segments.firstIndex(where: { $0.uid == uid }) else { return }
                    files[from.place.recording]!.segments[i].kind = "conversation"
                    files[from.place.recording]!.segments[i].summary = ConversationSummary(title: "Form")
                }
                func asks(hidden: Bool) -> [String] {
                    store.todos(in: [source(hidden: hidden).place]).map { "\($0.text.value), \($0.mine == true), \($0.owner ?? "nobody"), \($0.due.value.map { "\($0)" } ?? "any day")" }
                }
                func said(_ ask: Ask) -> [String] { ["\(ask.text), \(ask.mine), \(ask.owner ?? "nobody"), \(ask.due.map { "\($0)" } ?? "any day")"] }

                if labelledFirst { try label() }
                try summarize(hidden: hiddenFirst, before)
                // The recording's first summary knew all of it. The next one leaves out what became private.
                let knewAll = other == .wholeRecording && !labelledFirst
                if knewAll { try label() }
                if !isNew { try summarize(hidden: knewAll ? false : !hiddenFirst, before) }
                if knewAll, !hiddenChanges { try summarize(hidden: true, before) }
                if !labelledFirst, !knewAll { try label() }
                XCTAssertEqual(store.todos.count, 1)
                try summarize(hidden: hiddenChanges, change, id: sendsID ? store.todos.keys.first : nil)
                try hear(hidden: true)
                let which = "\(other), hiddenChanges \(hiddenChanges), hiddenFirst \(hiddenFirst), isLater \(isLater), labelledFirst \(labelledFirst), isNew \(isNew), sendsID \(sendsID), isLost \(isLost)"
                XCTAssertEqual(asks(hidden: hiddenChanges), said(change), which)
                XCTAssertEqual(asks(hidden: !hiddenChanges), said(before), which)
            } } } } }
        } } } }
        XCTAssertGreaterThan(count, 200)
    }

    /// Two recordings list one to-do, and in each the conversation behind it becomes private. Each new summary lacks those words, and
    /// neither recording speaks for the other one.
    func testATodoOfTwoRecordingsStaysWhenBothSummariesLackItsPrivateWords() throws {
        let fake = try FakeLibrary(), store = TodoStore(library: fake.folder)
        defer { fake.remove() }
        func summarize(_ id: UInt32, _ file: ConversationFile, _ reports: [TodoReport]) throws {
            try store.reconcile(reports, from: .init(recording: id, at: t0, in: file, leftOut: ModelGate.mcpClient.leftOut(of: file), knowsRest: true))
        }
        var files: [UInt32: ConversationFile] = [:]
        for id: UInt32 in [1, 2] {
            files[id] = try twoConversations(in: fake, isPrivate: false, id: id).0
            try summarize(id, files[id]!, [TodoReport(text: "Send the signed consent form")])
        }
        XCTAssertEqual(store.todos.values.map(\.mentions.count), [2])
        for id: UInt32 in [1, 2] { files[id] = try twoConversations(in: fake, id: id).0 }
        for id: UInt32 in [1, 2] { try summarize(id, files[id]!, []) }
        XCTAssertEqual(store.todos.values.map(\.mentions.count), [2])
    }

    /// Two private conversations list one to-do. The first one is now too short for a summary, and the second no longer lists it.
    func testATodoStaysWithThePrivateConversationThatIsTooShort() throws {
        let fake = try FakeLibrary(), store = TodoStore(library: fake.folder)
        defer { fake.remove() }
        var file = try twoConversations(in: fake).0
        XCTAssertTrue(file.setLabel(1, .private, by: "mac"))
        try fake.write("segments.json", String(decoding: file.encoded(), as: UTF8.self), id: 1)
        for c in file.segments { try store.reconcile([TodoReport(text: "Send the signed consent form")], from: .init(c, of: 1, in: file)) }
        try store.reconcile([], from: .init(file.segments[0], of: 1, in: file, isWritten: false))
        try store.reconcile([], from: .init(file.segments[1], of: 1, in: file))
        XCTAssertEqual(store.todos.values.map { $0.mentions.map(\.place) }, [[.conversation(ConversationRef(recording: 1, uid: 0))]])
    }

    /// Two conversations list one to-do. For one transcript, the sentence that asks for it in the second one belongs to the first one,
    /// which is private and speaks for both. Then the times are back as they were, and the first one is public and no longer asks.
    func testTheConversationThatSpeaksForAnotherOneKeepsItsTimes() throws {
        let fake = try FakeLibrary(), store = TodoStore(library: fake.folder)
        defer { fake.remove() }
        var file: ConversationFile?
        func hear(_ starts: [Double], _ word: String = "words") throws {
            file = .build(starts.map { .init(start: $0, end: $0 + 8, text: word) }, recordingStart: t0, wallApprox: false, previous: file)
            XCTAssertEqual(file!.segments.count, 2)
            try fake.write("segments.json", String(decoding: file!.encoded(), as: UTF8.self), id: 1)
        }
        func summarize(_ i: Int, _ reports: [TodoReport]) throws {
            try store.reconcile(reports, from: .init(file!.segments[i], of: 1, in: file!))
            file!.segments[i].kind = "conversation"
            file!.segments[i].summary = ConversationSummary(title: "Form")
        }
        try hear([0, 10, 20, 30, 159, 169, 296, 306, 350])
        for i in [0, 1] { try summarize(i, [TodoReport(text: "Send the signed consent form")]) }
        try hear([0, 10, 20, 30, 157, 167, 296, 306, 350])
        XCTAssertEqual(file!.segments[0].lines.count, 6)
        XCTAssertTrue(file!.setLabel(file!.segments[0].uid, .private, by: "mac"))
        try summarize(1, [])
        XCTAssertEqual(store.todos.values.map(\.mentions.count), [1])
        try hear([0, 10, 20, 30, 159, 169, 296, 306, 350], "corrected")
        XCTAssertEqual(file!.segments.map(\.isPrivate), [true, true])
        XCTAssertTrue(file!.setLabel(file!.segments[0].uid, .personal, by: "mac"))
        try summarize(0, [])
        XCTAssertEqual(store.todos.values.map(\.text.value), ["Send the signed consent form"])
    }

    /// The user makes a conversation private while a model on the Mac writes its new summary.
    func testASummaryCountsAsPrivateWhenItsConversationBecamePrivateMeanwhile() throws {
        let fake = try FakeLibrary(), store = TodoStore(library: fake.folder), (file, sources) = try twoConversations(in: fake, isPrivate: false)
        defer { fake.remove() }
        for source in sources { try store.reconcile([TodoReport(text: "Send the signed consent form to Alice")], from: source) }
        var now = file
        XCTAssertTrue(now.setLabel(0, .private, by: "mac"))
        try fake.write("segments.json", String(decoding: now.encoded(), as: UTF8.self), id: 1)
        try store.reconcile([TodoReport(text: "Send the signed consent form to Bob")], from: .init(file.segments[0], of: 1, in: now))
        XCTAssertEqual(store.todos(in: [sources[0].place]).map(\.text.value), ["Send the signed consent form to Bob"])
        XCTAssertEqual(store.todos(in: [sources[1].place]).map(\.text.value), ["Send the signed consent form to Alice"])
    }

    /// A summary of the whole recording left the private conversation out. That conversation then gets one of its own, in either
    /// order, and the user makes it public in between or not.
    func testARecordingSummaryAndTheConversationItLeftOutKeepTheirTodos() throws {
        let alice = "Send the signed consent form to Alice", bob = "Send the signed consent form to Bob"
        for (recordingFirst, becomesPublic) in [(true, false), (true, true), (false, false), (false, true)] {
            let fake = try FakeLibrary(), store = TodoStore(library: fake.folder)
            defer { fake.remove() }
            var (file, _) = try twoConversations(in: fake)
            let leftOut = ModelGate.mcpClient.leftOut(of: file)
            func whole() throws { try store.reconcile([TodoReport(text: alice)], from: .init(recording: 1, at: t0, in: file, leftOut: leftOut, knowsRest: true)) }
            func own() throws {
                try store.reconcile([TodoReport(text: bob)], from: .init(file.segments[0], of: 1, in: file))
                file.segments[0].kind = "conversation"
                file.segments[0].summary = ConversationSummary(title: "Form")
            }
            if recordingFirst { try whole() } else { try own() }
            if becomesPublic { XCTAssertTrue(file.setLabel(0, .personal, by: "mac")) }
            try fake.write("segments.json", String(decoding: file.encoded(), as: UTF8.self), id: 1)
            if recordingFirst { try own() } else { try whole() }
            XCTAssertEqual(store.todos(in: [.recording(1)]).map(\.text.value), [alice], "\(recordingFirst) \(becomesPublic)")
            XCTAssertEqual(store.todos(in: [.conversation(ConversationRef(recording: 1, uid: 0))]).map(\.text.value), [bob], "\(recordingFirst) \(becomesPublic)")
        }
    }

    /// One recording with two conversations, the first one private
    private func twoConversations(in fake: FakeLibrary, isPrivate: Bool = true, id: UInt32 = 1) throws -> (ConversationFile, [TodoMatching.Source]) {
        var file = ConversationFile.build([0.0, 1000].map { .init(start: $0, end: $0 + 8, text: "words") }, recordingStart: t0, wallApprox: false)
        if isPrivate { XCTAssertTrue(file.setLabel(0, .private, by: "mac")) }
        try fake.write("segments.json", String(decoding: file.encoded(), as: UTF8.self), id: id)
        return (file, file.segments.map { .init($0, of: id, in: file) })
    }

    /// Two conversations list one to-do. A new transcript corrects the name in the first one and cuts the second one in two. The
    /// part that still says the old name becomes private and never gets a summary.
    func testAnotherConversationsShareOfATodoStaysWithItsPrivateWords() throws {
        let alice = "Send the signed consent form to Alice", bob = "Send the signed consent form to Bob"
        let store = TodoStore(library: fake.folder)
        let starts: [Double] = [0, 10, 20, 30, 1000, 1010, 1020, 1030, 1250, 1260, 1270, 1280]
        let lines = starts.map { ConversationFile.Line(start: $0, end: $0 + 8, text: "Line \($0)") }
        var file = ConversationFile.build(lines, recordingStart: t0, wallApprox: false, params: Segmenter.Params(hardGap: 600))
        func summarize(_ i: Int, _ text: String?) throws {
            try store.reconcile(text.map { [TodoReport(text: $0)] } ?? [], from: .init(file.segments[i], of: 1, in: file))
            file.segments[i].kind = "conversation"
            file.segments[i].summary = ConversationSummary(title: "Form")
        }
        XCTAssertEqual(file.segments.count, 2)
        for i in [0, 1] { try summarize(i, alice) }
        XCTAssertEqual(store.todos.values.map(\.mentions.count), [2])

        file = .build(lines, recordingStart: t0, wallApprox: false, previous: file)
        XCTAssertEqual(file.segments.count, 3)
        XCTAssertTrue(file.setLabel(file.segments[2].uid, .private, by: "mac"))
        try summarize(0, bob)
        try summarize(1, nil)
        XCTAssertEqual(Set(store.todos.values.map(\.text.value)), [alice, bob])
    }

    /// A new cut took the private part out of conversation 0, whose to-dos still come from the summary of both.
    func testATodoFromBeforeACutWaitsForTheNewSummary() throws {
        try writeSegments { $0.segments[0].kind = nil }
        let store = TodoStore(library: fake.folder)
        try store.apply(TodoChange(saved: [todo(a, "Call the clinic", place(0))]))
        XCTAssertEqual(offered(store), [])
        try writeSegments()
        XCTAssertEqual(offered(store), ["Call the clinic"])
    }

    func testTheSourcesOfATodoCoverEveryConversationItMayComeFrom() {
        func conversations(_ uids: Range<Int>, waiting: Int? = nil) -> [Conversation] {
            uids.map { uid in
                var c = Conversation(index: uid, from: uid, to: uid + 1, start: 0, end: 1, wallStart: t0, wallEnd: t0 + 1)
                c.kind = uid == waiting ? nil : "conversation"
                return c
            }
        }
        func sources(_ t: Todo) -> [String] {
            t.sources { $0 == 1 ? conversations(0..<3, waiting: 2) : $0 == 2 ? conversations(0..<1) : [] }.map(\.rawValue).sorted()
        }
        var t = todo(a, "Send the quote", place(1))
        XCTAssertEqual(sources(t), ["1#1"])
        t.add(TodoMention(place: .recording(2), at: t0, position: 0))
        XCTAssertEqual(sources(t), ["1#1", "2", "2#0"])
        XCTAssertEqual(sources(todo(b, "Whole recording", .recording(1))), ["1", "1#0", "1#1", "1#2"])
        XCTAssertEqual(sources(todo(b, "Gone after a new cut", place(7))), ["1", "1#0", "1#1", "1#2"], "its speech may be in none of them")
        XCTAssertEqual(sources(todo(b, "Its conversation was cut again", place(2))), ["1", "1#0", "1#1", "1#2"])
        t.mayReturn = [3]
        XCTAssertEqual(sources(t), ["1#1", "2", "2#0", "3"], "nobody knows the conversations of a recording that isn't here")
    }

    func testATodoStaysPrivateAfterItsPrivateRecordingIsDeleted() throws {
        try writeSegments()
        let store = TodoStore(library: fake.folder)
        var t = todo(a, "Call the clinic", place(1))
        t.add(TodoMention(place: .conversation(ConversationRef(recording: 2, uid: 0)), at: t0 + 900, position: 0))
        try store.apply(TodoChange(saved: [t]))
        try store.willDelete(1)
        try FileManager.default.removeItem(at: fake.folder.appendingPathComponent("1"))
        try store.forget(1)
        XCTAssertEqual(store.todos[a]?.mentions.map(\.place.recording), [2])
        XCTAssertEqual(offered(store), [])
        // The recorder still has recording 1, and the user downloads it again
        try fake.write("transcript.json", "[]", id: 1)
        try fake.write("transcript.json", "[]", id: 2)
        XCTAssertEqual(offered(store), [])
        XCTAssertEqual(offered(TodoStore(library: fake.folder)), [])
    }

    /// Recording 1 named the owner. The user deletes its local copy while it is public and marks it private after the next download.
    func testATodoKnowsARecordingThatComesBackFromTheRecorder() throws {
        try writeSegments { $0.segments[1].label = nil }
        try fake.write("transcript.json", "[]", id: 2)
        let store = TodoStore(library: fake.folder), folder = fake.folder.appendingPathComponent("1")
        var t = todo(a, "Send the form", place(1))
        t.owner = "Dr. Zebra"
        t.add(TodoMention(place: .conversation(ConversationRef(recording: 2, uid: 0)), at: t0 + 900, position: 0))
        try store.apply(TodoChange(saved: [t]))
        func delete(canReturn: Bool) throws {
            try store.willDelete(1)
            try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: canReturn ? t0 : nil)
            try store.forget(1, canReturn: canReturn)
        }
        try delete(canReturn: true)
        XCTAssertEqual(offered(store), ["Send the form"])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(offered(store), ["Send the form"], "the app only looked for a file of it")
        try writeSegments { $0.segments[1].label = nil }
        try fake.write("transcript.json", "[]", id: 1)
        XCTAssertEqual(offered(store), ["Send the form"])
        try writeSegments()
        XCTAssertEqual(offered(TodoStore(library: fake.folder)), [])

        try writeSegments { $0.segments[1].label = nil }
        try delete(canReturn: false)
        XCTAssertNil(store.todos[a]?.mayReturn)
        XCTAssertEqual(offered(store), ["Send the form"])
    }

    /// Conversation 1 is private and has nothing to do with the to-do. Its time stays behind when the local copy goes.
    func testTheTimesThatADeletedRecordingLeavesHideNoPublicTodo() throws {
        try writeSegments()
        try fake.write("transcript.json", "[]", id: 2)
        let store = TodoStore(library: fake.folder), folder = fake.folder.appendingPathComponent("1")
        var t = todo(a, "Send the quote", place(0))
        t.add(TodoMention(place: .conversation(ConversationRef(recording: 2, uid: 0)), at: t0 + 900, position: 0))
        try store.apply(TodoChange(saved: [t]))
        for _ in 0..<2 {
            try store.willDelete(1)
            try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: t0)
            XCTAssertEqual(ConversationFile.load(folder.appendingPathComponent("segments.json"))?.holdsPrivate, true)
            try store.forget(1, canReturn: true)
            XCTAssertEqual(offered(store), ["Send the quote"])
            // The user downloads the audio again and deletes it before it is transcribed
            try fake.write("audio.ogg", "", id: 1)
        }
    }

    /// An agent's request reads the to-dos once. The user deletes a recording that came back while the request runs.
    func testAReaderThatStartedBeforeADeletionHidesThePrivateTodo() throws {
        try writeSegments { $0.segments[1].label = nil }
        try fake.write("transcript.json", "[]", id: 2)
        let store = TodoStore(library: fake.folder), folder = fake.folder.appendingPathComponent("1")
        var t = todo(a, "Send the form", place(1))
        t.add(TodoMention(place: .conversation(ConversationRef(recording: 2, uid: 0)), at: t0 + 900, position: 0))
        try store.apply(TodoChange(saved: [t]))
        try store.willDelete(1)
        try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: t0)
        try store.forget(1, canReturn: true)

        try writeSegments()
        try fake.write("transcript.json", "[]", id: 1)
        let reader = TodoStore(library: fake.folder)
        XCTAssertNil(reader.todos[a]?.fromPrivate)
        try store.willDelete(1)
        XCTAssertEqual(offered(reader), [])
        try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: nil)
        XCTAssertEqual(offered(reader), [], "the files are gone, and the records aren't updated yet")
        try store.forget(1)
        XCTAssertEqual(offered(reader), [])
        try store.apply(TodoChange(removed: [a]))
        XCTAssertEqual(offered(reader), [], "the record is gone too")
    }

    /// An agent's request reads the to-dos once. Meanwhile the app writes the summary of the public part of a conversation that
    /// a new cut split. The to-do is from the private part.
    func testAReaderThatStartedBeforeANewSummaryHidesThePrivateTodo() throws {
        try writeSegments { $0.segments[0].kind = nil }
        try fake.write("transcript.json", "[]", id: 1)
        let store = TodoStore(library: fake.folder)
        try store.apply(TodoChange(saved: [todo(a, "Private", place(0)), todo(b, "Work", place(0), position: 1)]))
        let reader = TodoStore(library: fake.folder)
        var source = TodoMatching.Source(place: place(0), at: t0, conversations: [0, 1])
        source.owed = [Conversation(index: 1, from: 0, to: 1, start: 0, end: 1, wallStart: t0, wallEnd: t0 + 1)]
        try store.reconcile([TodoReport(text: "Work")], from: source)
        try writeSegments()
        XCTAssertEqual(reader.todos(in: [place(0)], gate: .mcpClient).map(\.text.value), ["Work"])
        XCTAssertEqual(store.todos(in: [place(0)]).map(\.text.value), ["Work", "Private"])
        try store.apply(TodoChange(removed: [a]))
        XCTAssertEqual(reader.todos(in: [place(0)], gate: .mcpClient).map(\.text.value), ["Work"])
        // The record has public words now, but the reader still holds the old ones
        var work = try XCTUnwrap(store.todos[b])
        work.text = Stamped("Another public to-do", at: t0 + 60, by: Todo.summary)
        try store.apply(TodoChange(saved: [work]))
        XCTAssertEqual(reader.todos(in: [place(0)], gate: .mcpClient), [])
    }

    /// The app stops after the files are gone. Conversation 1 is private and has nothing to do with the to-do.
    func testADeletionThatStoppedIsFinishedWithoutHidingAPublicTodo() throws {
        try fake.write("transcript.json", "[]", id: 2)
        let folder = fake.folder.appendingPathComponent("1"), recordingStart = t0
        for (canReturn, retries) in [(true, true), (true, false), (false, true), (false, false)] {
            try writeSegments()
            try fake.write("transcript.json", "[]", id: 1)
            var t = todo(a, "Send the quote", place(0))
            t.add(TodoMention(place: .conversation(ConversationRef(recording: 2, uid: 0)), at: t0 + 900, position: 0))
            let before = TodoStore(library: fake.folder)
            try before.apply(TodoChange(saved: [t, todo(b, "Private", place(1))]))
            try before.willDelete(1)
            try before.finishDeletions()
            XCTAssertEqual(before.todos[a]?.mentions.count, 2, "the files are still there")
            try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: canReturn ? recordingStart : nil)

            let store = TodoStore(library: fake.folder)
            if retries {
                try store.willDelete(1)
                try store.forget(1, canReturn: canReturn)
            } else {
                try store.finishDeletions()
            }
            XCTAssertEqual(offered(store), ["Send the quote"], "\(canReturn) \(retries)")
            XCTAssertNil(store.todos[a]?.deleting)
            XCTAssertNil(store.todos[b])
        }
    }

    /// The to-do's file can't be read when the app starts. Its recording came back from the recorder and is private now.
    func testDeletingWaitsForATodoThatCannotBeRead() throws {
        try writeSegments { $0.segments[1].label = nil }
        try fake.write("transcript.json", "[]", id: 2)
        let recording = fake.folder.appendingPathComponent("1"), file = folder.appendingPathComponent("ob-aaaaaa.json")
        var t = todo(a, "Send the form", place(1))
        t.add(TodoMention(place: .conversation(ConversationRef(recording: 2, uid: 0)), at: t0 + 900, position: 0))
        let first = TodoStore(library: fake.folder)
        try first.apply(TodoChange(saved: [t]))
        try first.willDelete(1)
        try ConversationFile.removeRecording(recording, keepingPrivateTimeFrom: t0)
        try first.forget(1, canReturn: true)
        try writeSegments()
        try fake.write("transcript.json", "[]", id: 1)

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let store = TodoStore(library: fake.folder)
        XCTAssertEqual(store.unreadable, ["ob-aaaaaa.json"])
        XCTAssertThrowsError(try store.willDelete(1))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try store.willDelete(1)
        XCTAssertEqual(store.unreadable, [])
        try ConversationFile.removeRecording(recording, keepingPrivateTimeFrom: nil)
        try store.forget(1)
        XCTAssertEqual(offered(TodoStore(library: fake.folder)), [])

        try Data("{".utf8).write(to: folder.appendingPathComponent("ob-bbbbbb.json"))
        XCTAssertNoThrow(try TodoStore(library: fake.folder).willDelete(1), "nobody can read a broken file")
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder.path)
        XCTAssertThrowsError(try TodoStore(library: fake.folder).willDelete(1))
    }

    /// Writing fails, as on a full disk. Deleting a recording may be how the user frees space.
    func testOnlyAPrivateTodoThatCannotBeSavedStopsADeletion() throws {
        try writeSegments()
        try fake.write("transcript.json", "[]", id: 1)
        try fake.write("transcript.json", "[]", id: 2)
        func deleting(_ uid: Int) throws {
            let store = TodoStore(library: fake.folder)
            var shared = todo(a, "Shared", place(uid))
            shared.add(TodoMention(place: .recording(2), at: t0 + 900, position: 0))
            try store.apply(TodoChange(saved: [shared]))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            try store.willDelete(1)
        }
        XCTAssertNoThrow(try deleting(0))
        XCTAssertThrowsError(try deleting(1))
    }

    func testDeletingARecordingKeepsTheTodosOfItsPublicConversationPublic() throws {
        try writeSegments()
        try fake.write("transcript.json", "[]", id: 2)
        let store = TodoStore(library: fake.folder)
        var t = todo(a, "Send the quote", place(0))
        t.add(TodoMention(place: .recording(2), at: t0 + 900, position: 0))
        try store.apply(TodoChange(saved: [t]))
        try store.willDelete(1)
        try store.forget(1)
        XCTAssertEqual(offered(store), ["Send the quote"])
    }

    /// Conversation 1 named the owner while it was public. It dropped the to-do again before the user marked it private.
    func testATodoRemembersThePlacesThatNoLongerListIt() throws {
        try writeSegments { $0.segments[1].label = nil }
        let store = TodoStore(library: fake.folder)
        func list(_ reports: [TodoReport], _ uid: Int) throws {
            try store.reconcile(reports, from: .init(place: place(uid), at: t0 + Double(uid) * 600, conversations: [0, 1]))
        }
        try list([TodoReport(text: "Send the form")], 0)
        try list([TodoReport(text: "Send the form", owner: "Dr. Zebra")], 1)
        try list([], 1)
        XCTAssertEqual(store.todos.values.map(\.line), ["Send the form (Dr. Zebra)"])
        XCTAssertEqual(offered(store), ["Send the form"])
        try writeSegments()
        XCTAssertEqual(offered(store), [])
        XCTAssertEqual(offered(TodoStore(library: fake.folder)), [])
    }

    /// The app shows and labels the conversations of a returned recording also when its transcript couldn't be saved.
    func testAReturnedRecordingCountsWithoutASavedTranscript() throws {
        // The last cut finds no speech any more, or only voice typing, and keeps the private time.
        for isEmpty in [false, true] {
            let store = try storeSharingATodo { $0.segments[1].label = nil }
            try delete(1, from: store, canReturn: true)
            XCTAssertEqual(offered(store), ["Send the form"])
            try fake.write("audio.ogg", "", id: 1)
            try writeSegments { if isEmpty { $0 = .build([], recordingStart: self.t0, wallApprox: false, previous: $0) } }
            XCTAssertEqual(offered(store), [], "back, with private time, empty: \(isEmpty)")
            try delete(1, from: store, canReturn: false)
            XCTAssertEqual(offered(store), [], "deleted for good, empty: \(isEmpty)")
        }
    }

    /// One entry of `segments.json` can't be read. The conversation with the to-do can, and it isn't private.
    func testADeletedRecordingWithDamagedLabelsHasNotReturned() throws {
        let store = try storeSharingATodo { $0.segments[1].label = nil }
        try delete(1, from: store, canReturn: true) {
            try self.writeSegments { $0.damage = .broken }
        }
        XCTAssertEqual(offered(store), ["Send the form"])
        try fake.write("audio.ogg", "", id: 1)
        try delete(1, from: store, canReturn: false)
        XCTAssertEqual(offered(store), ["Send the form"])
    }

    /// The first deletion of a recording without labels stopped at a file that couldn't be removed.
    func testDeletingAgainAfterAFileThatCouldNotBeRemovedHidesNoPublicTodo() throws {
        for name in "agmtuvyz".map({ "\($0)-locked" }) {
            let store = try storeSharingATodo { $0.segments[1].label = nil }
            let folder = fake.folder.appendingPathComponent("1"), locked = folder.appendingPathComponent(name)
            try FileManager.default.removeItem(at: folder.appendingPathComponent("segments.json"))
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try Data().write(to: locked.appendingPathComponent("file"))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
            try store.willDelete(1)
            XCTAssertThrowsError(try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: nil))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try delete(1, from: store, canReturn: false)
            XCTAssertEqual(offered(store), ["Send the form"], name)
        }
    }

    /// Plays every order of what can happen to one of the two recordings that share a to-do. The to-do is hidden while the
    /// recording holds private time, and for good once the user deleted it like that. At any other moment it can be read.
    func testASharedTodoIsHiddenExactlyWhileItsWordsArePrivate() throws {
        enum Event: CaseIterable { case markPrivate, markWork, cutWithoutSpeech, list, unlist, deleteCopy, deleteForGood, stopDeleting, comeBack, comeBackWithoutTranscript }
        enum Copy { case here, onRecorder, gone }
        let recording = fake.folder.appendingPathComponent("1"), labels = recording.appendingPathComponent("segments.json")

        /// False when the last event can't happen after the others
        func play(_ events: [Event]) throws -> Bool {
            var store = try storeSharingATodo { $0.segments[1].label = nil }
            var copy = Copy.here, isPrivate = false, wasDeletedPrivate = false, hasSpeech = true
            func change(_ body: (inout ConversationFile) -> Void) throws {
                var f = try XCTUnwrap(ConversationFile.load(labels))
                body(&f)
                try f.encoded().write(to: labels)
            }
            func summarize(_ reports: [TodoReport]) throws {
                try change { $0.segments[1].kind = "conversation" }
                try store.reconcile(reports, from: .init(place: place(1), at: t0, conversations: [0, 1]))
            }
            for event in events {
                let isPossible = switch event {
                case .markPrivate, .markWork, .cutWithoutSpeech, .list, .unlist: copy == .here && hasSpeech
                case .deleteCopy, .deleteForGood, .stopDeleting: copy == .here
                case .comeBack, .comeBackWithoutTranscript: copy == .onRecorder
                }
                guard isPossible else { return false }
                switch event {
                case .markPrivate, .markWork:
                    isPrivate = event == .markPrivate
                    try change { XCTAssertTrue($0.setLabel(1, isPrivate ? .private : .work, by: "mac")) }
                case .cutWithoutSpeech:
                    hasSpeech = false
                    try change { $0 = .build([], recordingStart: t0, wallApprox: false, previous: $0) }
                case .list: try summarize([TodoReport(text: "Send the form", owner: "Dr. Zebra")])
                case .unlist: try summarize([])
                case .deleteCopy, .deleteForGood:
                    wasDeletedPrivate = wasDeletedPrivate || isPrivate
                    copy = event == .deleteCopy ? .onRecorder : .gone
                    try delete(1, from: store, canReturn: event == .deleteCopy)
                case .stopDeleting:
                    // The app stops before the labels go, and starts again.
                    wasDeletedPrivate = wasDeletedPrivate || isPrivate
                    try store.willDelete(1)
                    try? FileManager.default.removeItem(at: recording.appendingPathComponent("transcript.json"))
                    store = TodoStore(library: fake.folder)
                    try store.finishDeletions()
                case .comeBack, .comeBackWithoutTranscript:
                    copy = .here
                    hasSpeech = true
                    let lines = [0.0, 1000].map { ConversationFile.Line(start: $0, end: $0 + 8, text: "words") }
                    let f = ConversationFile.build(lines, recordingStart: t0, wallApprox: false, previous: ConversationFile.load(labels))
                    isPrivate = f.holdsPrivate
                    try FileManager.default.createDirectory(at: recording, withIntermediateDirectories: true)
                    if event == .comeBack { try fake.write("transcript.json", "[]", id: 1) }
                    try f.encoded().write(to: labels)
                }
            }
            let expected = isPrivate && copy == .here || wasDeletedPrivate ? [] : ["Send the form"]
            XCTAssertEqual(offered(store), expected, "\(events)")
            XCTAssertEqual(offered(TodoStore(library: fake.folder)), expected, "\(events), read again")
            return true
        }
        var orders: [[Event]] = [[], [.deleteCopy]]
        for _ in 0..<3 { orders = try orders.flatMap { order in try Event.allCases.map { order + [$0] }.filter(play) } }
        XCTAssertGreaterThan(orders.count, 300)
    }

    /// Conversation 1 of recording 1 names the owner of a to-do that recording 2 lists too.
    private func storeSharingATodo(_ change: (inout ConversationFile) -> Void) throws -> TodoStore {
        try? FileManager.default.removeItem(at: folder)
        try writeSegments(1, change)
        for id: UInt32 in [1, 2] { try fake.write("transcript.json", "[]", id: id) }
        let store = TodoStore(library: fake.folder)
        for (place, owner) in [(place(1), "Dr. Zebra"), (.recording(2), nil)] as [(TodoPlace, String?)] {
            try store.reconcile([TodoReport(text: "Send the form", owner: owner)], from: .init(place: place, at: t0, conversations: [0, 1]))
        }
        return store
    }

    private func delete(_ id: UInt32, from store: TodoStore, canReturn: Bool, meanwhile: () throws -> Void = {}) throws {
        try store.willDelete(id)
        try meanwhile()
        try ConversationFile.removeRecording(fake.folder.appendingPathComponent("\(id)"), keepingPrivateTimeFrom: canReturn ? t0 : nil)
        try store.forget(id, canReturn: canReturn)
    }

    /// A summary written after a new cut may no longer have words that a record keeps, because another list or the user holds it.
    func testATodoKeepsWordsFromBeforeACut() throws {
        try fake.write("transcript.json", "[]", id: 2)
        for isShared in [false, true] {
            try? FileManager.default.removeItem(at: folder)
            try writeSegments { $0.segments[1].label = nil }
            let store = TodoStore(library: fake.folder)
            func list(_ reports: [TodoReport], at place: TodoPlace, _ seconds: Double) throws {
                try store.reconcile(reports, from: .init(place: place, at: t0 + seconds, conversations: [0, 1]))
            }
            if isShared { try list([TodoReport(text: "Send the form")], at: .recording(2), 0) }
            try list([TodoReport(text: "Send the form", owner: "Dr. Zebra")], at: place(0), 60)
            if !isShared {
                var t = try XCTUnwrap(store.todos.values.first)
                t.setStatus(.done, at: t0 + 70, by: "mac")
                t.setStatus(.open, at: t0 + 80, by: "mac")
                try store.apply(TodoChange(saved: [t]))
            }
            try list(isShared ? [TodoReport(text: "Send the form")] : [], at: place(0), 60)
            XCTAssertEqual(store.todos.values.map(\.line), ["Send the form (Dr. Zebra)"], "shared: \(isShared)")
            XCTAssertEqual(offered(store), ["Send the form"], "shared: \(isShared)")
            try writeSegments()
            XCTAssertEqual(offered(store), [], "shared: \(isShared)")
        }
    }
}
