// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
@testable import OpenBeanMCP
import XCTest

/// A recording from Heart mode that mixes a private conversation with two others and has no summary. Every reading tool
/// is called, and no word of the private conversation may come back.
final class PrivateConversationToolTests: XCTestCase {
    private var fx: Fixture!
    private var tools: LibraryTools!
    private var heartAllowed = true
    private var acts = true
    private let id: UInt32 = 4001
    private var start: Date { Fixture.t0.addingTimeInterval(1800) } // 11-12 15:41
    private let secret = "biopsy"
    /// The time of the private conversation, as `leftOut` holds it
    private let call1 = [900.0, 909.0]

    private let lines: [[String: Any]] = [
        ["start": 1.0, "end": 4.0, "text": "The offer for the kitchen goes out today."],
        ["start": 5.0, "end": 8.0, "text": "Tomorrow we order the tiles."],
        ["start": 900.0, "end": 904.0, "text": "The doctor called about the biopsy."],
        ["start": 905.0, "end": 909.0, "text": "Nobody knows about the biopsy yet, tomorrow I hear more."],
        ["start": 1800.0, "end": 1804.0, "text": "Shall we eat pasta tomorrow?"],
        ["start": 1805.0, "end": 1809.0, "text": "Pasta sounds good to me."],
    ]

    override func setUpWithError() throws {
        fx = try Fixture()
        var index = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fx.folder.appendingPathComponent("index.json"))) as? [[String: Any]])
        var e = Fixture.entry(id, start: start, seconds: 1810, title: "Biopsy and kitchen")
        e["source"] = "heart"
        index.append(e)
        try fx.writeJSON("index.json", index)
        try fx.writeJSON("transcript.json", lines, id: id)
        try fx.writeJSON("note.json", ["path": "/Users/me/Notes/2026-11-12-biopsy.md", "writtenAt": 816_161_000.0], id: id)
        try fx.write("marks.json", #"{"version":1,"marks":[2,901,1801]}"#, id: id)
        try save(conversations)
        tools = session()
    }

    override func tearDown() { fx.remove() }

    private func session(dayStartHour: Int = 4, timeZone: TimeZone = Fixture.tz) -> LibraryTools {
        LibraryTools(location: LibraryLocation(folder: fx.folder, flavor: .release), timeZone: timeZone, dayStartHour: dayStartHour,
                     now: { Fixture.now },
                     heartTranscriptsAllowed: { [unowned self] in self.heartAllowed },
                     agentActionsAllowed: { [unowned self] in self.acts })
    }

    private var conversations: ConversationFile {
        var f = ConversationFile.build(lines.map { .init(start: $0["start"] as! Double, end: $0["end"] as! Double, text: $0["text"] as! String) },
                                       recordingStart: start, wallApprox: false)
        f.segments[1].label = AppliedLabel(.private, source: .manual, at: start, by: "mac")
        return f
    }

    private func save(_ f: ConversationFile) throws {
        try fx.write("segments.json", String(decoding: try f.encoded(), as: UTF8.self), id: id)
    }

    private func saveSummary(leftOut: [[Double]]?) throws {
        var o: [String: Any] = ["summary": ["title": "Biopsy and kitchen", "summary": "The biopsy and the kitchen offer.",
                                            "keyPoints": ["The biopsy is secret"], "actionItems": ["Wait for the biopsy"]],
                                "model": "local", "createdAt": 816_161_000.0, "appliedTitle": "Biopsy and kitchen"]
        if let leftOut { o["leftOut"] = leftOut }
        try fx.writeJSON("summary.json", o, id: id)
    }

    private func saveSummary(title: String, text: String, todos: [String] = [], applied: String? = nil, leftOut: [[Double]]) throws {
        var o: [String: Any] = ["summary": ["title": title, "summary": text, "keyPoints": [], "actionItems": todos],
                                "model": "cloud", "createdAt": 816_161_000.0, "leftOut": leftOut]
        if let applied { o["appliedTitle"] = applied }
        try fx.writeJSON("summary.json", o, id: id)
    }

    private func ref(_ uid: Int) -> ConversationRef { ConversationRef(recording: id, uid: uid) }

    private func saveDay(leftOut: [ConversationRef]?, first: DayConversation? = nil, overview: String = "Kitchen and pasta.") throws {
        let at = start
        var entries = (0..<3).map {
            DayConversation(ref: ref($0), wallStart: at.addingTimeInterval(Double($0) * 900 + 1), wallEnd: at.addingTimeInterval(Double($0) * 900 + 9),
                            title: $0 == 1 ? "Biopsy" : "Other")
        }
        if let first { entries[0] = first }
        let day = DayFile(date: "2026-11-12", timeZone: "Asia/Shanghai", dayStartHour: 4, signature: "s", status: .diary,
                          conversations: entries,
                          diary: Diary(overview: overview,
                                       highlights: [DiaryItem(text: "Tiles come tomorrow", refs: [ref(0)]), DiaryItem(text: "A biopsy", refs: [ref(1)])],
                                       decisions: [DiaryItem(text: "Keep the biopsy quiet", refs: [ref(0), ref(1)])],
                                       todos: [DiaryItem(text: "Order tiles", refs: [ref(0)]), DiaryItem(text: "Ask about the biopsy", refs: [ref(1)])],
                                       people: [DiaryName(name: "Mia", refs: [ref(0), ref(1)]), DiaryName(name: "Dr. Biopsy", refs: [ref(1)])]),
                          model: "local", createdAt: Fixture.now, leftOut: leftOut)
        try FileManager.default.createDirectory(at: DayFile.folder(library: fx.folder, date: "2026-11-12"), withIntermediateDirectories: true)
        try day.encoded().write(to: DayFile.url(library: fx.folder, date: "2026-11-12"))
    }

    private func call(_ name: String, _ args: [String: JSON]) throws -> ToolResult {
        try XCTUnwrap(tools.call(name, arguments: args))
    }

    /// Calls every reading tool in every way that reaches the private conversation. Its first word is part of the query, so
    /// only answers that don't repeat the query are searched for it.
    private func assertNothingLeaks(_ state: String, line: UInt = #line) throws {
        let rec = JSON.int(Int(id))
        let calls: [(String, [String: JSON])] = [
            ("list_recordings", [:]), ("list_recordings", ["query": "tomorrow"]), ("list_recordings", ["needs_summary": true]),
            ("get_recording", ["id": rec]), ("get_recording", ["id": 1001]),
            ("get_transcript", ["id": rec]), ("get_transcript", ["id": rec, "conversation": 1]),
            ("get_transcript", ["id": rec, "start_seconds": 890, "end_seconds": 910]),
            ("search_recordings", ["query": "tomorrow"]), ("search_recordings", ["query": "tiles"]), ("search_recordings", ["query": "pasta"]),
            ("search_recordings", ["query": "form"]), ("day_overview", ["date": "2026-11-12"]),
        ]
        for allowed in [true, false] {
            heartAllowed = allowed
            for (name, args) in calls {
                let r = try call(name, args)
                let all = (r.text + String(describing: r.structured)).lowercased()
                for word in [secret, "doctor", "nobody knows"] {
                    XCTAssertFalse(all.contains(word), "\(state), \(name) \(args): \(all)", line: line)
                }
            }
            XCTAssertEqual(try call("search_recordings", ["query": .string(secret)]).structured?["total"], 0, state, line: line)
            XCTAssertEqual(try call("list_recordings", ["query": .string(secret)]).structured?["total"], 0, state, line: line)
        }
        heartAllowed = true
    }

    func testAMixedRecordingWithoutASummary() throws {
        try assertNothingLeaks("no summary")

        let t = try call("get_transcript", ["id": .int(Int(id))])
        XCTAssertEqual(t.structured?["segments"]?.array?.count, 4)
        XCTAssertEqual(t.structured?["total_segments"], 4)
        XCTAssertTrue(t.text.contains("holds a private conversation"), t.text)
        XCTAssertTrue(try call("get_transcript", ["id": .int(Int(id)), "conversation": 1]).isError)
        XCTAssertFalse(try call("get_transcript", ["id": .int(Int(id)), "conversation": 2]).isError)

        let r = try call("get_recording", ["id": .int(Int(id))])
        XCTAssertEqual(r.structured?["title"], .null)
        XCTAssertEqual(r.structured?["note_path"], .null)
        XCTAssertEqual(r.structured?["has_private_conversation"], true)
        XCTAssertEqual(r.structured?["conversations"]?.array?.map { $0["private"] }, [nil, true, nil])
        XCTAssertEqual(r.structured?["marks"]?.array?.compactMap { $0["conversation"]?.number }, [0, 1, 2], "marks still find their conversation")

        let found = try call("search_recordings", ["query": "pasta"])
        XCTAssertEqual(found.structured?["total"], 1)
        XCTAssertTrue(found.text.contains("[30:00]"), "\(found.text)")
    }

    func testAPrivateConversationsOwnSummaryStaysHidden() throws {
        var f = conversations
        f.segments[0].summary = ConversationSummary(title: "Kitchen", summary: "The offer goes out.", todos: ["Order tiles"])
        f.segments[1].summary = ConversationSummary(title: "Biopsy", summary: "The doctor called.", decisions: ["Keep the biopsy quiet"],
                                                    todos: ["Ask about the biopsy"], people: ["Doctor"])
        f.segments[1].kind = "conversation"
        var edits = ConversationEdits()
        edits.title = Stamped("Biopsy", at: start, by: "mac")
        f.segments[1].edits = edits
        try save(f)
        try assertNothingLeaks("conversation summaries")
        XCTAssertTrue(try call("get_recording", ["id": .int(Int(id))]).text.contains("Kitchen — The offer goes out."))
    }

    func testASummaryShowsOnlyWhenItLeftThePrivateConversationOut() throws {
        for leftOut in [nil, [], [[1, 8]]] as [[[Double]]?] {
            try saveSummary(leftOut: leftOut)
            try assertNothingLeaks("summary with leftOut \(String(describing: leftOut))")
            let r = try call("get_recording", ["id": .int(Int(id))])
            XCTAssertEqual(r.structured?["summary"], .null)
            XCTAssertEqual(r.structured?["has_summary"], true)
            XCTAssertTrue(r.text.contains("Summary: kept back"), r.text)
        }
        // A summary that left it out may be read, and so may the title it gave
        try fx.writeJSON("summary.json", ["summary": ["title": "Kitchen", "summary": "The offer goes out.", "keyPoints": [], "actionItems": []],
                                          "model": "cloud", "createdAt": 816_161_000.0, "leftOut": [call1]], id: id)
        let r = try call("get_recording", ["id": .int(Int(id))])
        XCTAssertTrue(r.text.contains("The offer goes out."), r.text)
        XCTAssertEqual(r.structured?["title"], "Kitchen", "not the title the recording carries")
        try assertNothingLeaks("clean summary")
    }

    func testTheDayLosesPrivateItems() throws {
        var f = conversations
        f.segments[0].kind = "conversation"
        f.segments[0].summary = ConversationSummary(title: "Kitchen")
        try save(f)
        for (uid, text) in [(0, "Order tiles"), (1, "Ask about the biopsy")] { try fx.record([TodoReport(text: text)], in: .conversation(ref(uid))) }
        try saveDay(leftOut: nil)
        try assertNothingLeaks("day by a model that saw it")
        let kept = try call("day_overview", ["date": "2026-11-12"])
        XCTAssertEqual(kept.structured?["diary_kept_back"], true)
        XCTAssertEqual(kept.structured?["diary"]?["overview"], .null)
        XCTAssertEqual(kept.structured?["diary"]?["highlights"]?.array?.count, 0)
        XCTAssertEqual(kept.structured?["diary"]?["todos"]?.array?.map { $0["text"] }, ["Order tiles"])
        XCTAssertEqual(kept.structured?["diary"]?["people"]?.array?.map { $0["name"] }, ["Mia"])

        try saveDay(leftOut: [ref(1)])
        try assertNothingLeaks("day by a model that didn't see it")
        let clean = try call("day_overview", ["date": "2026-11-12"])
        XCTAssertNil(clean.structured?["diary_kept_back"])
        XCTAssertEqual(clean.structured?["diary"]?["overview"], "Kitchen and pasta.")
        XCTAssertEqual(clean.structured?["diary"]?["highlights"]?.array?.map { $0["text"] }, ["Tiles come tomorrow"])
    }

    /// The app writes the to-dos of every conversation into the recording's summary, also those of one the summary left out.
    func testASummarysActionItemsHoldNoPrivateTodo() throws {
        let store = TodoStore(library: fx.folder)
        for (uid, text) in [(0, "Order tiles"), (1, "Ask about the biopsy")] {
            try store.reconcile([TodoReport(text: text)], from: .init(place: .conversation(ref(uid)), at: start, conversations: [0, 1, 2]))
        }
        var f = conversations
        f.segments[0].kind = "conversation"
        try save(f)
        try saveSummary(title: "Kitchen", text: "The offer goes out.", todos: ["Order tiles", "Ask about the biopsy"], leftOut: [call1])
        try assertNothingLeaks("action items")
        let r = try call("get_recording", ["id": .int(Int(id))])
        XCTAssertEqual(r.structured?["summary"]?["action_items"], ["Order tiles"])

        // A record that can't be read may be the private one's
        for name in try FileManager.default.contentsOfDirectory(atPath: fx.folder.appendingPathComponent("todos").path) {
            try Data("{".utf8).write(to: fx.folder.appendingPathComponent("todos/\(name)"))
        }
        try assertNothingLeaks("action items without records")
    }

    /// The title on the recording stayed from an older summary that saw the private conversation.
    func testATitleKeptFromAnOlderSummaryIsHidden() throws {
        try saveSummary(title: "Kitchen", text: "The offer goes out.", applied: "Biopsy and kitchen", leftOut: [call1])
        try assertNothingLeaks("older title")
        XCTAssertEqual(try call("get_recording", ["id": .int(Int(id))]).structured?["title"], "Kitchen")
    }

    /// The day was written while conversation 0 still covered the call, and a later cut made the call conversation 1.
    func testADayWrittenBeforeTheCutIsHidden() throws {
        for (state, start, end) in [("wider entry", 0.0, 909.0), ("entry without a time", -1e9, -1e9)] {
            try saveDay(leftOut: [ref(1)], first: DayConversation(ref: ref(0), wallStart: self.start.addingTimeInterval(start),
                                                                  wallEnd: self.start.addingTimeInterval(end), title: "Kitchen, biopsy"),
                        overview: "The biopsy and the kitchen.")
            try assertNothingLeaks(state)
            let r = try call("day_overview", ["date": "2026-11-12"])
            XCTAssertEqual(r.structured?["diary_kept_back"], true, state)
        }
        // The same entry in a recording with nothing private shows
        var f = conversations
        f.segments[1].label = nil
        try save(f)
        XCTAssertTrue(try call("day_overview", ["date": "2026-11-12"]).text.contains("The biopsy and the kitchen."))
    }

    /// Nobody can tell which conversation an unreadable entry or source named.
    func testADayWithAnUnreadableConversationIsHidden() throws {
        let url = DayFile.url(library: fx.folder, date: "2026-11-12")
        func damage(_ change: (inout [String: Any]) -> Void) throws {
            var day = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            change(&day)
            try JSONSerialization.data(withJSONObject: day).write(to: url)
        }
        for (part, key) in [(1, "ref"), (0, "wallStart"), (0, "wallEnd")] {
            // Conversation 0 was written while it still held the call
            try saveDay(leftOut: [ref(1)], first: DayConversation(ref: ref(0), wallStart: start.addingTimeInterval(1),
                                                                  wallEnd: start.addingTimeInterval(909), title: "Kitchen"),
                        overview: "The biopsy and the kitchen.")
            try damage { day in
                var all = day["conversations"] as! [[String: Any]]
                all[part][key] = "x"
                day["conversations"] = all
            }
            try assertNothingLeaks("a conversation's \(key)")
            XCTAssertEqual(try call("day_overview", ["date": "2026-11-12"]).structured?["diary_kept_back"], true)
        }

        // A name from the call that conversation 0 held then, and its entry is lost
        try saveDay(leftOut: [ref(1)])
        try damage { day in
            var all = day["conversations"] as! [[String: Any]], diary = day["diary"] as! [String: Any]
            all[0]["ref"] = "x"
            diary["people"] = [["name": "Dr. Biopsy", "refs": [ref(0).description]], ["name": "Sam", "refs": [ref(2).description]]]
            (day["conversations"], day["diary"]) = (all, diary)
        }
        try assertNothingLeaks("a name without its entry")
        XCTAssertEqual(try call("day_overview", ["date": "2026-11-12"]).structured?["diary"]?["people"]?.array?.map { $0["name"] }, ["Sam"])

        // The private conversation's entry is gone without a trace, and only the sources name it
        try saveDay(leftOut: nil, overview: "The biopsy and the kitchen.")
        try damage { day in
            var all = day["conversations"] as! [[String: Any]]
            all.remove(at: 1)
            day["conversations"] = all
        }
        try assertNothingLeaks("a source without its entry")
        XCTAssertEqual(try call("day_overview", ["date": "2026-11-12"]).structured?["diary_kept_back"], true)

        // The lines about a private conversation that the app added on the device
        try saveDay(leftOut: [ref(1)])
        try damage { day in
            var diary = day["diary"] as! [String: Any]
            for (list, i) in [("highlights", 1), ("decisions", 0), ("people", 1)] {
                var items = diary[list] as! [[String: Any]]
                items[i]["refs"] = (items[i]["refs"] as! [String]).map { $0 == ref(1).description ? "x" : $0 }
                diary[list] = items
            }
            day["diary"] = diary
        }
        try assertNothingLeaks("a source")
        let r = try call("day_overview", ["date": "2026-11-12"]).structured
        XCTAssertEqual(r?["diary_kept_back"], true)
        XCTAssertEqual(r?["diary"]?["people"]?.array?.map { $0["name"] }, ["Mia"])
    }

    /// The summary left conversation 1 out while conversation 0 still held a part of the call.
    func testASummaryWrittenBeforeThePrivateConversationGrewIsHidden() throws {
        try saveSummary(title: "Kitchen", text: "The biopsy and the offer.", leftOut: [[905.0, 909.0]])
        try assertNothingLeaks("summary of an older cut")
    }

    /// The next transcription heard nothing where the private conversation was.
    func testASummaryStaysHiddenWhenThePrivateSpeechIsGone() throws {
        let rest = lines.filter { ($0["start"] as! Double) < 900 || ($0["start"] as! Double) > 910 }
        try fx.writeJSON("transcript.json", rest, id: id)
        try save(ConversationFile.build(rest.map { .init(start: $0["start"] as! Double, end: $0["end"] as! Double, text: $0["text"] as! String) },
                                        recordingStart: start, wallApprox: false, previous: conversations))
        try saveSummary(leftOut: nil)
        try saveDay(leftOut: nil)
        try assertNothingLeaks("private speech gone")
        XCTAssertEqual(try call("get_transcript", ["id": .int(Int(id))]).structured?["segments"]?.array?.count, 4)

        // An agent that reads the recording now sees nothing private, so its summary shows
        let args: [String: JSON] = ["id": .int(Int(id)), "title": "Kitchen", "summary": "The offer goes out.", "replace": true]
        XCTAssertFalse(try call("save_summary", args).isError)
        XCTAssertTrue(try call("get_recording", ["id": .int(Int(id))]).text.contains("The offer goes out."))
    }

    /// Two conversations list one to-do. Its text may come from the private one.
    func testATodoSharedWithAPrivateConversationIsHidden() throws {
        var f = conversations
        f.segments[0].summary = ConversationSummary(title: "Kitchen", summary: "The offer goes out.", todos: ["Order tiles", "Ask about the biopsy"])
        f.segments[0].kind = "conversation"
        try save(f)
        let store = TodoStore(library: fx.folder)
        try store.reconcile([TodoReport(text: "Order tiles"), TodoReport(text: "Ask about the biopsy")],
                            from: .init(place: .conversation(ref(0)), at: start, conversations: [0, 1, 2]))
        let shared = try XCTUnwrap(store.todos.values.first { $0.text.value == "Ask about the biopsy" })
        try store.reconcile([TodoReport(id: shared.id, text: "Ask about the biopsy")],
                            from: .init(place: .conversation(ref(1)), at: start, conversations: [0, 1, 2]))
        try assertNothingLeaks("shared to-do")
        let r = try call("get_recording", ["id": .int(Int(id))])
        XCTAssertEqual(r.structured?["conversations"]?.array?.first?["todos"], ["Order tiles"])
    }

    /// A public recording repeats a to-do whose owner only the private conversation names. Its next conversation summary drops
    /// the to-do again. The recording's summary, the conversation's and the day still have the line.
    func testSavedTodosOfAPublicRecordingHoldNoWordsOfAPrivateOne() throws {
        let public1 = ConversationRef(recording: 1001, uid: 0)
        var open = conversations
        open.segments[1].label = nil
        try save(open)
        try FileManager.default.removeItem(at: fx.folder.appendingPathComponent("todos"))
        let store = TodoStore(library: fx.folder)
        for (place, owner) in [(TodoPlace.conversation(ref(1)), "Dr. Biopsy"), (.conversation(public1), nil), (.recording(1001), nil)] as [(TodoPlace, String?)] {
            try store.reconcile([TodoReport(text: "Send the form", owner: owner)], from: .init(place: place, at: start, conversations: [0, 1, 2]))
        }
        let todo = try XCTUnwrap(store.todos.values.first)
        XCTAssertEqual(store.todos.values.map(\.line), ["Send the form (Dr. Biopsy)"])
        try fx.writeJSON("summary.json", ["summary": ["title": "Office", "summary": "Papers.", "keyPoints": [], "actionItems": [todo.line]],
                                          "model": "cloud", "createdAt": 816_161_000.0], id: 1001)
        let spoken = try XCTUnwrap(RecordingLibrary(folder: fx.folder).transcript(1001).value)
        var other = ConversationFile.build(spoken.map { .init(start: $0.start, end: $0.end, text: $0.text) }, recordingStart: Fixture.t0, wallApprox: false)
        other.segments[0].kind = "conversation"
        other.segments[0].summary = ConversationSummary(title: "Office", summary: "Papers.", todos: [todo.line])
        try fx.write("segments.json", String(decoding: try other.encoded(), as: UTF8.self), id: 1001)
        func saveDay(_ id: TodoID?) throws {
            let c = other.segments[0]
            let day = DayFile(date: "2026-11-12", timeZone: "Asia/Shanghai", dayStartHour: 4, signature: "s", status: .diary,
                              conversations: [DayConversation(ref: public1, wallStart: c.wallStart, wallEnd: c.wallEnd, title: "Office")],
                              diary: Diary(overview: "Papers.", highlights: [], decisions: [],
                                           todos: [DiaryItem(text: "Send the form", owner: "Dr. Biopsy", refs: [public1], todo: id)], people: []),
                              model: "cloud", createdAt: Fixture.now)
            try FileManager.default.createDirectory(at: DayFile.folder(library: fx.folder, date: "2026-11-12"), withIntermediateDirectories: true)
            try day.encoded().write(to: DayFile.url(library: fx.folder, date: "2026-11-12"))
        }
        try saveDay(todo.id)
        XCTAssertEqual(try call("day_overview", ["date": "2026-11-12"]).structured?["diary"]?["todos"]?.array?.map { $0["owner"] }, ["Dr. Biopsy"])

        try save(conversations)
        try assertNothingLeaks("shared to-do")
        for place in [TodoPlace.conversation(public1), .recording(1001)] {
            try store.reconcile([], from: .init(place: place, at: start, conversations: [0]))
        }
        for id in [todo.id, nil] {
            try saveDay(id)
            try assertNothingLeaks("saved lines, day with \(id == nil ? "no ids" : "ids")")
        }
        try FileManager.default.removeItem(at: fx.folder.appendingPathComponent("todos"))
        try assertNothingLeaks("no records")
        XCTAssertEqual(try call("get_recording", ["id": 1001]).structured?["summary"]?["action_items"], [])
    }

    func testLabelsThatCantBeReadHideTheRecording() throws {
        try fx.write("segments.json", "{\"version\": 3, \"segm", id: id)
        try assertNothingLeaks("broken labels")
        XCTAssertEqual(try call("get_transcript", ["id": .int(Int(id))]).structured?["segments"]?.array?.count, 0)

        // The transcript changed and the conversations aren't cut again yet, so nobody can tell which lines are private
        try save(conversations)
        var changed = lines
        changed[0]["text"] = "The offer for the kitchen is out."
        try fx.writeJSON("transcript.json", changed, id: id)
        try assertNothingLeaks("stale cut")
        XCTAssertEqual(try call("get_transcript", ["id": .int(Int(id))]).structured?["segments"]?.array?.count, 0)
    }

    func testTheTitleStaysHiddenWithoutTheLocalCopy() throws {
        try ConversationFile.removeRecording(fx.folder.appendingPathComponent("\(id)"), keepingPrivateTimeFrom: start)
        try assertNothingLeaks("local copy deleted")
    }

    /// The app deletes the files first and writes the index in the background.
    func testTheTitleOfARecordingThatWasJustDeletedIsHidden() throws {
        try ConversationFile.removeRecording(fx.folder.appendingPathComponent("\(id)"), keepingPrivateTimeFrom: nil)
        try assertNothingLeaks("the index still lists it")
    }

    /// The app creates the folder again when it looks for a file of the recording.
    func testADeletedRecordingStaysHiddenBehindAnEmptyFolder() throws {
        try fx.record([TodoReport(text: "Ask about the biopsy")], in: .conversation(ref(1)))
        try saveDay(leftOut: nil)
        let index = fx.folder.appendingPathComponent("index.json"), folder = fx.folder.appendingPathComponent("\(id)")
        let all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [[String: Any]])
        try fx.writeJSON("index.json", all.filter { $0["id"] as? UInt32 != id })
        try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: nil)
        for state in ["no folder", "empty folder", "only sent times"] {
            if state == "only sent times" {
                var sent = ConversationFile.withoutCut()
                XCTAssertTrue(sent.noteSent([0...1810]))
                try save(sent)
            }
            try assertNothingLeaks(state)
            XCTAssertEqual(try call("day_overview", ["date": "2026-11-12"]).structured?["diary_kept_back"], true, state)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    func testAnAgentsSummaryRecordsWhatItDidNotSee() throws {
        func leftOut() -> [ClosedRange<Double>]? { RecordingLibrary(folder: fx.folder).summary(id).value?.leftOut }
        let args: [String: JSON] = ["id": .int(Int(id)), "title": "Kitchen", "summary": "The offer goes out.", "replace": true]
        XCTAssertFalse(try call("save_summary", args).isError)
        XCTAssertNil(leftOut(), "the agent read nothing in this session, so nobody knows what it saw")

        _ = try call("get_transcript", ["id": .int(Int(id))])
        XCTAssertFalse(try call("save_summary", args).isError)
        XCTAssertEqual(leftOut(), [900...909])
        XCTAssertTrue(try call("get_recording", ["id": .int(Int(id))]).text.contains("The offer goes out."))

        // Marked private after the agent read it
        var f = conversations
        f.segments[2].label = f.segments[1].label
        try save(f)
        XCTAssertFalse(try call("save_summary", args).isError)
        XCTAssertEqual(leftOut(), [900...909])
        XCTAssertFalse(try call("get_recording", ["id": .int(Int(id))]).text.contains("The offer goes out."))
    }

    /// Otherwise the summary's to-dos would replace those of the words the agent never got.
    func testAnAgentReadsAgainAfterAPrivateConversationTurnedPublic() throws {
        let args: [String: JSON] = ["id": .int(Int(id)), "title": "Kitchen", "summary": "The offer goes out.", "replace": true]
        _ = try call("get_transcript", ["id": .int(Int(id))])
        var f = conversations
        XCTAssertTrue(f.setLabel(1, .personal, by: "mac"))
        try save(f)
        _ = try call("list_recordings", [:])
        XCTAssertTrue(try call("save_summary", args).text.contains("Read it again from the start"))
        _ = try call("get_transcript", ["id": .int(Int(id)), "start_seconds": 1000])
        XCTAssertTrue(try call("save_summary", args).isError)
        _ = try call("get_transcript", ["id": .int(Int(id))])
        XCTAssertFalse(try call("save_summary", args).isError)
    }

    /// Its words were public when the agent looked for others
    func testARecordingThatACallOnlyPassedOverIsNotRead() throws {
        var open = conversations
        XCTAssertTrue(open.setLabel(1, .personal, by: "mac"))
        for (name, args) in [("list_recordings", ["query": "nobodysaidthis"]), ("search_recordings", ["query": "nobodysaidthis"]),
                             ("list_recordings", ["query": "biopsy"]), ("search_recordings", ["query": "biopsy"])] as [(String, [String: JSON])] {
            tools = session()
            try save(open)
            _ = try call(name, args)
            try save(conversations)
            _ = try call("get_transcript", ["id": .int(Int(id))])
            XCTAssertEqual(tools.leftOut[id], args["query"] == "biopsy" ? [] : [900...909], "\(name) \(args)")
        }
    }

    /// Without the words, its conversations' summaries are all an agent can read.
    func testSummariesCountAsReadingWhereTheWordsAreNotShown() throws {
        heartAllowed = false
        let args: [String: JSON] = ["id": .int(Int(id)), "title": "Kitchen", "summary": "The offer goes out.", "replace": true]
        func mayLack() -> [ClosedRange<Double>]? { RecordingLibrary(folder: fx.folder).summary(id).value?.mayLack }
        var f = conversations
        for i in f.segments.indices { f.segments[i].summary = i == 1 ? nil : ConversationSummary(title: "Talk") }
        try save(f)
        _ = try call("get_transcript", ["id": .int(Int(id))])
        XCTAssertTrue(f.setLabel(1, .personal, by: "mac"))
        for kind in [nil, "fragment"] {
            f.segments[1].kind = kind
            try save(f)
            _ = try call("get_transcript", ["id": .int(Int(id))])
            XCTAssertFalse(try call("save_summary", args).isError)
            XCTAssertEqual(mayLack(), [900...909], "the agent saw nothing of the second conversation")
        }
        f.segments[1].kind = "conversation"
        f.segments[1].summary = ConversationSummary(title: "Talk")
        try save(f)
        XCTAssertTrue(try call("save_summary", args).text.contains("Read it again from the start"))
        _ = try call("get_transcript", ["id": .int(Int(id))])
        XCTAssertFalse(try call("save_summary", args).isError)
        XCTAssertNil(mayLack())
        XCTAssertNil(RecordingLibrary(folder: fx.folder).summary(id).value?.leftOut, "nothing is private")
    }

    func testATodoSurvivesASummaryByAnAgentThatCouldNotSeeItsWords() throws {
        heartAllowed = false
        var f = conversations
        for i in [0, 2] {
            f.segments[i].kind = "conversation"
            f.segments[i].summary = ConversationSummary(title: "Kitchen", summary: "Offer.")
        }
        f.segments[1].kind = "fragment"
        try save(f)
        let store = TodoStore(library: fx.folder)
        try store.reconcile([TodoReport(text: "Call the doctor")], from: .init(place: .recording(id), at: start, conversations: [0, 1, 2]))
        _ = try call("get_transcript", ["id": .int(Int(id))])
        XCTAssertTrue(f.setLabel(1, .personal, by: "mac"))
        try save(f)
        XCTAssertFalse(try call("get_transcript", ["id": .int(Int(id))]).text.contains("doctor"))
        XCTAssertFalse(try call("save_summary", ["id": .int(Int(id)), "title": "Kitchen", "summary": "Offer.", "replace": true]).isError)
        let saved = try XCTUnwrap(RecordingLibrary(folder: fx.folder).summary(id).value)
        try store.reconcile([], from: .init(recording: id, at: start, in: f, leftOut: saved.leftOut, mayLack: saved.mayLack, knowsRest: false))
        XCTAssertEqual(store.todos(ofRecording: id).map(\.line), ["Call the doctor"])
    }

    /// An agent that knows the words from an earlier session saves them without reading the recording again.
    func testSavingASummaryDoesNotCountAsReading() throws {
        let one: [String: JSON] = ["id": .int(Int(id))]
        for _ in 1...2 {
            XCTAssertFalse(try call("save_summary", one.merging(["title": "Call", "summary": "A biopsy", "replace": true]) { a, _ in a }).isError)
            XCTAssertNil(tools.leftOut[id])
            let read = try XCTUnwrap(session().call("get_recording", arguments: one))
            XCTAssertFalse(read.text.contains("A biopsy"), read.text)
        }
        _ = try call("get_transcript", one)
        XCTAssertFalse(try call("save_summary", one.merging(["title": "Kitchen", "summary": "Clean kitchen", "replace": true]) { a, _ in a }).isError)
        XCTAssertTrue(try XCTUnwrap(session().call("get_recording", arguments: one)).text.contains("Clean kitchen"))
    }

    func testAFailedCallAndADiaryOfOtherDaysCountAsReadingNothing() throws {
        var open = conversations
        XCTAssertTrue(open.setLabel(1, .personal, by: "mac"))
        try saveDay(leftOut: [])
        for (name, args, fails) in [("list_recordings", ["query": "unrelated", "needs_summary": "false"], true),
                                    ("day_overview", ["date": "2026-11-12"], false)] as [(String, [String: JSON], Bool)] {
            // Its day starts after the recording, so the day before has the recording and this one only an old diary
            tools = session(dayStartHour: 23)
            try save(open)
            let shown = try call(name, args)
            XCTAssertEqual(shown.isError, fails, name)
            XCTAssertFalse(shown.text.contains("Kitchen and pasta."))
            XCTAssertNil(tools.leftOut[id], name)
        }

        // Seen from another time zone, the day has none of its recordings, but the diary still tells of them
        let elsewhere = TimeZone(identifier: "America/Los_Angeles")!
        tools = session(timeZone: elsewhere)
        XCTAssertTrue(try call("day_overview", ["date": "2026-11-12"]).text.contains("Kitchen and pasta."))
        XCTAssertEqual(tools.leftOut[id], [])

        // The model wrote each of these with the whole day in view
        for diary in [Diary(overview: "A day."), Diary(highlights: [DiaryItem(text: "A day", refs: [])]), Diary(decisions: [DiaryItem(text: "Go", refs: [])])] {
            var day = try XCTUnwrap(RecordingLibrary(folder: fx.folder).day("2026-11-12"))
            day.diary = diary
            try day.encoded().write(to: DayFile.url(library: fx.folder, date: day.date))
            tools = session(timeZone: elsewhere)
            _ = try call("day_overview", ["date": "2026-11-12"])
            XCTAssertEqual(tools.leftOut[id], [], "\(diary)")
        }

        // Its writer left this one out
        var apart = try XCTUnwrap(RecordingLibrary(folder: fx.folder).day("2026-11-12"))
        apart.diary = Diary(overview: "A day.")
        apart.conversations = apart.conversations.filter { $0.ref == ref(1) }
        apart.leftOut = [ref(1)]
        try apart.encoded().write(to: DayFile.url(library: fx.folder, date: apart.date))
        tools = session(timeZone: elsewhere)
        XCTAssertTrue(try call("day_overview", ["date": "2026-11-12"]).text.contains("A day."))
        XCTAssertNil(tools.leftOut[id])
        try saveDay(leftOut: [])

        // Kept back, only its names tell of a recording
        for people in [[DiaryName(name: "Mia", refs: [ref(0)])], [DiaryName(name: "Dr. Biopsy", refs: [ref(1)])]] {
            var day = try XCTUnwrap(RecordingLibrary(folder: fx.folder).day("2026-11-12"))
            day.diary?.people = people
            day.diary?.things = []
            try day.encoded().write(to: DayFile.url(library: fx.folder, date: day.date))
            try save(conversations)
            tools = session(timeZone: elsewhere)
            let shown = try call("day_overview", ["date": "2026-11-12"])
            XCTAssertEqual(shown.structured?["diary_kept_back"], true, shown.text)
            XCTAssertEqual(tools.leftOut[id], people[0].name == "Mia" ? [900...909] : nil, shown.text)
        }

        // A day too short for a diary tells nothing
        var day = try XCTUnwrap(RecordingLibrary(folder: fx.folder).day("2026-11-12"))
        day.diary = nil
        day.status = .brief
        try day.encoded().write(to: DayFile.url(library: fx.folder, date: day.date))
        tools = session(timeZone: elsewhere)
        let shown = try call("day_overview", ["date": "2026-11-12"])
        XCTAssertNotNil(shown.structured?["diary_skipped"], shown.text)
        XCTAssertNil(tools.leftOut[id])
    }

    /// The to-do belongs to a shown recording, and its owner was only named in another one.
    func testAnAgentKnowsTheRecordingThatASharedTodoTookItsWordsFrom() throws {
        var open = conversations
        XCTAssertTrue(open.setLabel(1, .personal, by: "mac"))
        open.segments[1].kind = "conversation"
        open.segments[1].summary = ConversationSummary(title: "Call")
        try save(open)
        let store = TodoStore(library: fx.folder)
        try store.reconcile([TodoReport(text: "Send the form", owner: "Dr. Biopsy")], from: .init(open.segments[1], of: id, in: open))
        try store.reconcile([TodoReport(text: "Send the form"), TodoReport(text: "Buy orange juice")],
                            from: .init(place: .recording(1001), at: Fixture.t0, conversations: []))
        for (name, args, showsTodo) in [("search_recordings", ["query": "form"], true), ("list_recordings", ["query": "form"], true),
                                        ("get_recording", ["id": 1001], true), ("get_transcript", ["id": 1001], false),
                                        ("search_recordings", ["query": "周会"], false), ("list_recordings", ["query": "周会"], false),
                                        ("list_recordings", ["needs_summary": true, "query": "周会"], false),
                                        ("search_recordings", ["query": "orange"], false), ("list_recordings", ["query": "orange"], false),
                                       ] as [(String, [String: JSON], Bool)] {
            tools = session()
            try save(open)
            let shown = try call(name, args)
            if !showsTodo { XCTAssertFalse((shown.text + String(describing: shown.structured)).contains("Send the form"), name) }
            XCTAssertTrue(open.setLabel(1, .private, by: "mac"))
            try save(open)
            _ = try call("get_transcript", ["id": .int(Int(id))])
            XCTAssertEqual(tools.leftOut[id], showsTodo ? [] : [900...909], "\(name) \(args)")
            XCTAssertTrue(open.setLabel(1, .personal, by: "mac"))
        }
    }

    /// The app changes the label while a call runs. What the call shows and what it counts as read go together.
    func testALabelThatChangesDuringACall() throws {
        var open = conversations
        XCTAssertTrue(open.setLabel(1, .personal, by: "mac"))
        open.segments[1].kind = "conversation"
        open.segments[1].summary = ConversationSummary(title: "Call")
        try save(open)
        let store = TodoStore(library: fx.folder)
        try store.reconcile([TodoReport(text: "Send the form", owner: "Dr. Biopsy")], from: .init(open.segments[1], of: id, in: open))
        try store.reconcile([TodoReport(text: "Send the form")], from: .init(place: .recording(1001), at: Fixture.t0, conversations: []))
        func library() -> AgentLibrary { AgentLibrary(RecordingLibrary(folder: fx.folder)) }

        var l = library()
        XCTAssertEqual(l.summary(1001)?.actionItems, ["Send the form (Dr. Biopsy)"])
        XCTAssertNil(l.leftOut[id], "nothing is shown yet")
        try save(conversations)
        XCTAssertEqual(l.summary(1001)?.actionItems, ["Send the form (Dr. Biopsy)"], "one call goes by one state")
        l.showsTodos(of: 1001)
        XCTAssertEqual(l.leftOut[id], [])

        l = library()
        XCTAssertTrue(l.holdsPrivate(id))
        try save(open)
        XCTAssertEqual(l.summary(1001)?.actionItems, [], "this call found the conversation private")
        l.showsTodos(of: 1001)
        XCTAssertEqual(l.leftOut[id], [900...909])

        l = library()
        XCTAssertFalse(l.holdsPrivate(id))
        try save(conversations)
        XCTAssertEqual(l.summary(1001)?.actionItems, [], "it is private on disk now")
    }

    /// The list tells that a query matched. The to-do that matched is deleted before the list is written.
    func testAListCountsTheMatchesItWasMadeFrom() throws {
        var open = conversations
        XCTAssertTrue(open.setLabel(1, .personal, by: "mac"))
        try save(open)
        let store = TodoStore(library: fx.folder)
        try store.reconcile([TodoReport(text: "Send the form", owner: "Mia")], from: .init(place: .recording(id), at: start, conversations: []))
        try store.reconcile([TodoReport(text: "Send the form")], from: .init(place: .recording(1001), at: Fixture.t0, conversations: []))
        var looks = 0
        tools = LibraryTools(location: LibraryLocation(folder: fx.folder, flavor: .release), timeZone: Fixture.tz, dayStartHour: 4, now: { Fixture.now },
                             heartTranscriptsAllowed: { [unowned self] in
            looks += 1
            // Once for each recording while the list is filtered
            if looks == (try? AgentLibrary(RecordingLibrary(folder: self.fx.folder)).recordings().count) {
                try? FileManager.default.removeItem(at: self.fx.folder.appendingPathComponent("1001/summary.json"))
            }
            return true
        }, agentActionsAllowed: { true })
        XCTAssertTrue(try call("list_recordings", ["query": "Mia"]).text.contains("id 1001"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.folder.appendingPathComponent("1001/summary.json").path))
        XCTAssertEqual(tools.leftOut[id], [])
    }

    /// The day lists the to-dos of conversations also when the recording has no summary.
    func testAnAgentKnowsTheRecordingThatAConversationsTodoTookItsWordsFrom() throws {
        var open = conversations
        XCTAssertTrue(open.setLabel(1, .personal, by: "mac"))
        try save(open)
        let day = Fixture.t0 + 15 * 3600
        let spoken = lines.map { ConversationFile.Line(start: $0["start"] as! Double, end: $0["end"] as! Double, text: $0["text"] as! String) }
        var other = ConversationFile.build(spoken, recordingStart: day, wallApprox: false)
        for i in other.segments.indices { other.segments[i].summary = ConversationSummary(title: "Talk", todos: ["Send the form"]) }
        try fx.writeJSON("index.json", [Fixture.entry(id, start: start, seconds: 1810), Fixture.entry(4002, start: day, seconds: 1810),
                                        Fixture.entry(4003, start: day + 86_400, seconds: 60)])
        try fx.writeJSON("transcript.json", [["start": 0.0, "end": 9.0, "text": "The form again."]], id: 4003)
        try fx.writeJSON("summary.json", ["summary": ["title": "Form", "summary": "The form.", "keyPoints": [], "actionItems": []], "model": "m",
                                          "createdAt": 816_161_000.0] as [String: Any], id: 4003)
        try fx.writeJSON("transcript.json", lines, id: 4002)
        try fx.write("segments.json", String(decoding: try other.encoded(), as: UTF8.self), id: 4002)
        let store = TodoStore(library: fx.folder)
        try store.reconcile([TodoReport(text: "Send the form", owner: "Dr. Biopsy")], from: .init(open.segments[1], of: id, in: open))
        try store.reconcile([TodoReport(text: "Send the form")], from: .init(other.segments[0], of: 4002, in: other))
        try store.reconcile([TodoReport(text: "Send the form")], from: .init(place: .recording(4003), at: day + 86_400, conversations: []))
        for (name, args, showsTodo) in [("day_overview", ["date": "2026-11-13"], true), ("day_overview", ["date": "2026-11-14"], true),
                                        ("get_recording", ["id": 4002], true),
                                        ("get_transcript", ["id": 4002, "conversation": 0], true),
                                        ("get_transcript", ["id": 4002, "conversation": 2], false),
                                       ] as [(String, [String: JSON], Bool)] {
            tools = session()
            let shown = try call(name, args)
            XCTAssertEqual(String(describing: shown.structured).contains("Send the form"), showsTodo, shown.text)
            XCTAssertEqual(tools.leftOut[id], showsTodo ? [] : nil, "\(name) \(args)")
        }

        let entries = other.segments.map {
            DayConversation(ref: .init(recording: 4002, uid: $0.uid), wallStart: $0.wallStart, wallEnd: $0.wallEnd, hash: $0.hash)
        }
        let file = DayFile(date: "2026-11-13", timeZone: "Asia/Shanghai", dayStartHour: 4, signature: "s", status: .diary, conversations: entries,
                           diary: Diary(overview: "A form."), model: "local", createdAt: Fixture.now)
        try FileManager.default.createDirectory(at: DayFile.folder(library: fx.folder, date: file.date), withIntermediateDirectories: true)
        try file.encoded().write(to: DayFile.url(library: fx.folder, date: file.date))
        let library = AgentLibrary(RecordingLibrary(folder: fx.folder))
        XCTAssertEqual(library.day(file.date, startHour: 4)?.file.diary?.todos.map(\.owner), ["Dr. Biopsy"])
        XCTAssertEqual(library.leftOut[id], [], "the diary's to-do took its owner from there")
    }

    /// Where the words aren't shown, summaries, to-dos and OpenBean's requests can still tell the agent what was said.
    func testAnAgentMayKnowAConversationWithoutItsWords() throws {
        heartAllowed = false
        let said = "The doctor called about the biopsy.", one: [String: JSON] = ["id": .int(Int(id))]
        var open = conversations
        XCTAssertTrue(open.setLabel(1, .personal, by: "mac"))
        XCTAssertTrue(open.noteSent([open.segments[1].span]))
        let store = TodoStore(library: fx.folder)
        for place in [TodoPlace.recording(id), .recording(1001)] {
            try store.reconcile([TodoReport(text: said)], from: .init(place: place, at: start, conversations: []))
        }
        let request = AgentLLMQueue.Request(createdAt: Fixture.now, expiresAt: Fixture.now + 600, purpose: "recording summary",
                                            messages: [.init(role: "user", content: said)], responseSchema: nil, maxTokens: 1000, temperature: 0.2)
        try tools.queue.submit(request)
        for (name, args) in [("get_recording", one), ("get_recording", ["id": 1001]), ("next_llm_request", ["wait_seconds": 0])] as [(String, [String: JSON])] {
            for isPrivateWhenSaved in [false, true] {
                tools = session()
                if name == "next_llm_request" { tools.queue.remove(request.id); try tools.queue.submit(request) }
                try save(open)
                try saveSummary(title: "Call", text: said, leftOut: [])
                XCTAssertTrue(try call(name, args).text.contains(said), name)
                if isPrivateWhenSaved { try save(conversations.sent(from: open)) }
                _ = try call("get_transcript", one)
                XCTAssertFalse(try call("save_summary", one.merging(["title": "Kitchen", "summary": .string(said), "replace": true]) { a, _ in a }).isError)
                try save(conversations.sent(from: open))
                tools = session()
                XCTAssertFalse(try call("get_recording", one).text.contains(said), "\(name) \(isPrivateWhenSaved)")
            }
        }
    }

    /// The agent's summary has a to-do from a conversation it saw no words of, because an earlier summary told of it.
    func testATodoThatAnAgentTookFromASummaryStaysWhenItsConversationBecomesPrivate() throws {
        heartAllowed = false
        let task = "Call the doctor about the biopsy.", one: [String: JSON] = ["id": .int(Int(id))]
        var f = conversations
        XCTAssertTrue(f.setLabel(1, .personal, by: "mac"))
        try save(f)
        try saveSummary(title: "Health", text: task, leftOut: [])
        XCTAssertTrue(try call("get_recording", one).text.contains(task))
        _ = try call("get_transcript", one)
        XCTAssertFalse(try call("save_summary", one.merging(["title": "Health", "summary": "Follow up.", "replace": true,
                                                            "action_items": [.string(task)]]) { a, _ in a }).isError)
        let saved = try XCTUnwrap(RecordingLibrary(folder: fx.folder).summary(id).value), store = TodoStore(library: fx.folder)
        try store.reconcile(saved.actionItems.map { TodoReport(text: $0) },
                            from: .init(recording: id, at: start, in: f, leftOut: saved.leftOut, mayLack: saved.mayLack, knowsRest: false))
        XCTAssertTrue(f.setLabel(1, .private, by: "mac"))
        try store.reconcile([], from: .init(recording: id, at: start, in: f, leftOut: ModelGate.mcpClient.leftOut(of: f), knowsRest: true))
        XCTAssertEqual(store.todos(ofRecording: id).map(\.line), [task])
    }

    /// OpenBean's requests carry the words of conversations, and only the recording knows which.
    func testAnAgentThatServesRequestsKnowsWhatWasSentToAModel() throws {
        var f = conversations
        XCTAssertTrue(f.noteSent([f.segments[1].span]))
        // A to-do of the recording was sent while its local copy was deleted
        var away = ConversationFile.withoutCut()
        XCTAssertTrue(away.noteSent([0...1810]))
        var back = ConversationFile.build(lines.map { .init(start: $0["start"] as! Double, end: $0["end"] as! Double, text: $0["text"] as! String) },
                                          recordingStart: start, wallApprox: false, previous: away)
        XCTAssertTrue(back.setLabel(1, .private, by: "mac"))
        let request = AgentLLMQueue.Request(createdAt: Fixture.now, expiresAt: Fixture.now + 600, purpose: "conversation summary",
                                            messages: [.init(role: "user", content: "The doctor called about the biopsy.")],
                                            responseSchema: nil, maxTokens: 1000, temperature: 0.2)
        let args: [String: JSON] = ["id": .int(Int(id)), "title": "Kitchen", "summary": "The doctor called.", "replace": true]
        for (f, serves) in [(f, false), (f, true), (back, true)] {
            try save(f)
            tools = session()
            if serves {
                tools.queue.remove(request.id)
                try tools.queue.submit(request)
                XCTAssertTrue(try call("next_llm_request", ["wait_seconds": 0]).text.contains("doctor"))
            }
            _ = try call("get_transcript", ["id": .int(Int(id))])
            XCTAssertFalse(try call("save_summary", args).isError)
            XCTAssertEqual(RecordingLibrary(folder: fx.folder).summary(id).value?.leftOut, serves ? [] : [900...909])
            XCTAssertNotEqual(try call("get_recording", ["id": .int(Int(id))]).text.contains("The doctor called."), serves)
        }
    }

    /// The app adds highlights it finds on the device to a diary whose model left those conversations out.
    func testAnAgentKnowsWhatADiarysOwnItemsTellOf() throws {
        let f = conversations, date = "2026-11-12", about = "biopsy results"
        var open = f
        XCTAssertTrue(open.setLabel(1, .personal, by: "mac"))
        let entries = f.segments.map { DayConversation(ref: ref($0.uid), wallStart: $0.wallStart, wallEnd: $0.wallEnd, hash: $0.hash) }
        let item = DiaryItem(text: about, refs: [ref(1)]), name = DiaryName(name: about, refs: [ref(1)])
        try FileManager.default.createDirectory(at: DayFile.folder(library: fx.folder, date: date), withIntermediateDirectories: true)
        for diary in [Diary(highlights: [item]), Diary(decisions: [item]), Diary(overview: "A day.", people: [name]), Diary(overview: "A day.", things: [name])] {
            let day = DayFile(date: date, timeZone: "Asia/Shanghai", dayStartHour: 4, signature: "s", status: .diary, conversations: entries,
                              diary: diary, model: "m", createdAt: Fixture.now, leftOut: entries.map(\.ref))
            try day.encoded().write(to: DayFile.url(library: fx.folder, date: date))
            // There the recording is on another day, so only the diary tells of it
            tools = session(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
            try save(open)
            let shown = try call("day_overview", ["date": .string(date)])
            XCTAssertTrue(String(describing: shown.structured).contains(about))
            try save(f)
            _ = try call("get_transcript", ["id": .int(Int(id))])
            XCTAssertFalse(try call("save_summary", ["id": .int(Int(id)), "title": "Kitchen", "summary": .string("Kitchen and " + about), "replace": true]).isError)
            tools = session()
            XCTAssertFalse(try call("get_recording", ["id": .int(Int(id))]).text.contains(about))
        }
    }

    /// The first call found no transcript yet, so nothing seemed to be kept from the agent.
    func testATodoStaysWhenTheAgentFirstSawItsRecordingBeforeTheTranscript() throws {
        heartAllowed = false
        let late: UInt32 = 5001, task = "Order the tiles.", store = TodoStore(library: fx.folder), file = conversations
        var entry = Fixture.entry(late, start: start, seconds: 1810, transcribed: false)
        entry["source"] = "heart"
        try fx.writeJSON("index.json", [entry])
        XCTAssertTrue(try call("list_recordings", [:]).text.contains("5001"))
        entry["transcribed"] = true
        try fx.writeJSON("index.json", [entry])
        try fx.writeJSON("transcript.json", lines, id: late)
        try fx.write("segments.json", String(decoding: try file.encoded(), as: UTF8.self), id: late)
        try store.reconcile([TodoReport(text: task)], from: .init(recording: late, at: start, in: file, leftOut: [file.segments[1].span], knowsRest: true))
        XCTAssertFalse(try call("save_summary", ["id": .int(Int(late)), "title": "Kitchen", "summary": "Plan the kitchen"]).isError)
        let saved = try XCTUnwrap(RecordingLibrary(folder: fx.folder).summary(late).value)
        try store.reconcile([], from: .init(recording: late, at: start, in: file, leftOut: saved.leftOut, mayLack: saved.mayLack, knowsRest: false))
        XCTAssertEqual(store.todos(ofRecording: late).map(\.line), [task])
    }

    /// Its first look came before the transcript, and what a later answer kept back is open again when it saves.
    func testAnAgentReadsAgainWhatAnyAnswerKeptFromIt() throws {
        let late: UInt32 = 5001, one: [String: JSON] = ["id": .int(Int(late))]
        let save = one.merging(["title": "Kitchen", "summary": "Plan the kitchen", "replace": true]) { a, _ in a }
        var file = conversations, entry = Fixture.entry(late, start: start, seconds: 1810, transcribed: false)
        try fx.writeJSON("index.json", [entry])
        XCTAssertTrue(try call("list_recordings", [:]).text.contains("5001"))
        entry["transcribed"] = true
        try fx.writeJSON("index.json", [entry])
        try fx.writeJSON("transcript.json", lines, id: late)
        try fx.write("segments.json", String(decoding: try file.encoded(), as: UTF8.self), id: late)
        XCTAssertFalse(try call("get_recording", one).isError)
        XCTAssertTrue(file.setLabel(1, .personal, by: "mac"))
        try fx.write("segments.json", String(decoding: try file.encoded(), as: UTF8.self), id: late)
        XCTAssertTrue(try call("save_summary", save).text.contains("Read it again from the start"))
        _ = try call("get_transcript", one)
        XCTAssertFalse(try call("save_summary", save).isError)
        XCTAssertNil(RecordingLibrary(folder: fx.folder).summary(late).value?.mayLack)
    }

    func testARecordingWithOnlyPrivateConversationsTakesNoSummary() throws {
        var f = conversations
        for i in f.segments.indices { f.segments[i].label = AppliedLabel(.private, source: .manual, at: start, by: "mac") }
        try save(f)
        XCTAssertEqual(try call("list_recordings", ["needs_summary": true]).structured?["recordings"]?.array?.compactMap { $0["id"]?.number }, [1002])
        XCTAssertTrue(try call("save_summary", ["id": .int(Int(id)), "title": "T", "summary": "S"]).isError)
        XCTAssertFalse(RecordingLibrary(folder: fx.folder).hasSummary(id))
    }

    func testASentenceThatMovedOutOfAPrivateConversationStaysPrivate() throws {
        let first = (0..<10).map { ConversationFile.Line(start: Double($0) * 10, end: Double($0) * 10 + 8, text: "Appointment number \($0)") }
        let said = "The test is positive.", after = first + [.init(start: 218.1, end: 219.1, text: said)]
        var old = ConversationFile.build(first + [.init(start: 217, end: 218, text: said)], recordingStart: start, wallApprox: false)
        XCTAssertTrue(old.setLabel(old.segments[0].uid, .private, by: "mac"))
        let now = ConversationFile.build(after, recordingStart: start, wallApprox: false, previous: old)
        XCTAssertEqual(now.segments.count, 2)
        try save(now)
        try fx.writeJSON("transcript.json", after.map { ["start": $0.start, "end": $0.end, "text": $0.text] as [String: Any] }, id: id)
        let result = try call("get_transcript", ["id": .int(Int(id))])
        XCTAssertFalse(result.text.contains(said), result.text)
        XCTAssertEqual(ModelGate(sendsTextOffDevice: true).withheld(after, file: now), Set(after.indices))
    }
}

private extension ConversationFile {
    /// The same labels, with what `other` noted as sent
    func sent(from other: ConversationFile) -> ConversationFile {
        var f = self
        for i in f.segments.indices { f.segments[i].sentOffDevice = other.segments[i].sentOffDevice }
        return f
    }
}
