// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import XCTest

/// Random histories of one recording: new cuts and transcripts, labels, and summaries by models that get all words or only
/// the public ones. Five people talk in turn, and each asks for one thing.
final class TodoHistoryTests: XCTestCase {
    private static let names = ["Alice", "Bob", "Carol", "Dave", "Erin"], starts = [0.0, 440, 980, 1720, 2160]
    private let t0 = Date(timeIntervalSince1970: 1_797_586_500)

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct History {
        let fake: FakeLibrary, store: TodoStore, t0: Date
        var random: Random
        var file: ConversationFile
        var lines: [(name: String, line: ConversationFile.Line)] = []
        var log: [String] = []
        /// Makes every text new
        var round: Int?
        /// Whose words the step's summary knew. It may take one request for a similar one, so a loss there says nothing.
        var heard: Set<String> = []

        init(seed: UInt64, _ fake: FakeLibrary, t0: Date) throws {
            (self.fake, self.t0) = (fake, t0)
            store = TodoStore(library: fake.folder)
            random = Random(state: seed)
            var ids = Random(state: ~seed)
            store.randomID = { .random(using: &ids) }
            file = ConversationFile(transcriptHash: "", params: .standard, segments: [])
            try cut(hearing: Set(names), hardGap: 700)
        }

        /// The talks lie 340 to 640 seconds apart, so `hardGap` decides which of them are one conversation.
        mutating func cut(hearing heard: Set<String>, hardGap: Double) throws {
            // Up to 25 seconds, so a short sentence can leave the time it had before
            let shift = Double.random(in: 0...25, using: &random)
            lines = []
            for (name, start) in zip(names, starts) where heard.contains(name) {
                for i in 0..<[1, 1, 1, 2, 5].randomElement(using: &random)! {
                    let at = start + shift + Double(i) * 15
                    lines.append((name, .init(start: at, end: at + 2, text: "\(name) says \(Int.random(in: 0...3, using: &random))")))
                }
            }
            file = .build(lines.map(\.line), recordingStart: t0, wallApprox: false, params: Segmenter.Params(hardGap: hardGap), previous: file)
            log.append("cut \(heard.sorted()) \(hardGap) -> \(file.segments.map { "\($0.uid)\($0.isPrivate ? "p" : "")" })")
            try save()
        }

        func save() throws {
            try fake.write("transcript.json", "[]", id: 1)
            try fake.write("segments.json", String(decoding: file.encoded(), as: UTF8.self), id: 1)
        }

        func names(in c: Conversation) -> [String] { names.filter { n in lines[c.lines].contains { $0.name == n } } }
        /// Who said something in private that the last transcript didn't hear
        func silent(_ parts: [Conversation]) -> [String] {
            zip(names, starts).filter { name, start in
                !lines.contains { $0.name == name } && parts.contains { $0.start < start + 40 && $0.end > start }
            }.map(\.0)
        }
        /// Whose words are private now
        var hidden: Set<String> { Set(file.segments.filter(\.isPrivate).flatMap(names(in:)) + silent(file.unheard)) }
        /// Those without a summary of their own
        var owed: Set<String> {
            let open = file.unheard.filter { o in !file.segments.contains { $0.uid == o.uid && $0.summary != nil } }
            return Set(file.segments.filter { $0.isPrivate && $0.summary == nil }.flatMap(names(in:)) + silent(open))
        }

        /// The same request for everyone, so the texts are alike, in words that change from summary to summary
        mutating func reports(_ names: [String]) -> [TodoReport] {
            if let round { return names.map { TodoReport(text: "Task number \(round) is about \($0)") } }
            return names.map { TodoReport(text: ["Send the signed consent form to \($0)", "Send \($0) the consent form", "Get the paperwork to \($0)"]
                .randomElement(using: &random)!) }
        }

        mutating func summarize(_ i: Int) throws {
            let c = file.segments[i], isWritten = c.lines.count > 1
            log.append("summary of \(c.uid) \(names(in: c)) written \(isWritten)")
            let reports = isWritten ? reports(names(in: c)) : []
            try store.reconcile(reports, from: .init(c, of: 1, in: file, isWritten: isWritten))
            file.segments[i].kind = isWritten ? "conversation" : "fragment"
            file.segments[i].summary = isWritten ? ConversationSummary(title: "Talk") : nil
            try save()
            try store.dropLostConversations(of: 1, in: file)
        }

        /// A model on the device lacks only the private words that the last transcript didn't hear
        mutating func summarizeRecording(onDevice: Bool) throws {
            let leftOut = ModelGate(sendsTextOffDevice: !onDevice).leftOut(of: file)
            let known = names.filter { n in file.segments.contains { (onDevice || !$0.isPrivate) && names(in: $0).contains(n) } }
            if onDevice { heard = Set(known) }
            log.append("recording summary \(known), on the device \(onDevice), without \(leftOut ?? [])")
            try store.reconcile(reports(known), from: .init(recording: 1, at: t0, in: file, leftOut: leftOut, knowsRest: true))
        }

        mutating func step() throws {
            heard = []
            switch Int.random(in: 0..<10, using: &random) {
            case 0, 1:
                try cut(hearing: Set(names.filter { _ in Int.random(in: 0..<6, using: &random) > 0 }), hardGap: [300, 400, 550, 700].randomElement(using: &random)!)
            case 2, 3:
                guard let c = file.segments.randomElement(using: &random) else { return }
                let label: ConversationLabel = c.isPrivate ? .personal : .private
                _ = file.setLabel(c.uid, label, by: "mac")
                log.append("\(c.uid) \(names(in: c)) is \(label)")
                try save()
            case 4, 5, 6:
                if let i = file.segments.indices.randomElement(using: &random) { try summarize(i) }
            case 7: try summarizeRecording(onDevice: true)
            default: try summarizeRecording(onDevice: false)
            }
        }

        private var names: [String] { TodoHistoryTests.names }
        private var starts: [Double] { TodoHistoryTests.starts }
    }

    private func names(_ todos: some Sequence<Todo>) -> Set<String> {
        Set(todos.flatMap { t in Self.names.filter { t.text.value.contains($0) } })
    }

    func testNoHistoryLosesOrShowsAPrivateTodo() throws {
        // `FIRST` plays 60 others
        let first = UInt64(ProcessInfo.processInfo.environment["FIRST"] ?? "0")!
        for seed in first..<first + 60 {
            let fake = try FakeLibrary()
            defer { fake.remove() }
            var h = try History(seed: seed, fake, t0: t0)
            for _ in 0..<25 {
                let had = names(h.store.todos.values), owed = h.owed
                let early = TodoStore(library: fake.folder)
                try h.step()
                // Said in private, and neither this summary nor one of its own knows it
                let lost = owed.intersection(h.owed).intersection(had).subtracting(h.heard).subtracting(names(h.store.todos.values))
                XCTAssertEqual(lost, [], "seed \(seed) lost it\n" + h.log.joined(separator: "\n"))
                for reader in [early, TodoStore(library: fake.folder)] {
                    let shown = names(reader.todos(ofRecording: 1, gate: .mcpClient)).intersection(h.hidden)
                    XCTAssertEqual(shown, [], "seed \(seed) shows it\n" + h.log.joined(separator: "\n"))
                    if !lost.isEmpty || !shown.isEmpty { return }
                }
            }
            // Nothing else changes, and only summaries without the private words arrive
            var counts: [Int] = []
            for round in 0..<12 {
                h.round = round
                for i in h.file.segments.indices where !h.file.segments[i].isPrivate { try h.summarize(i) }
                try h.summarizeRecording(onDevice: seed.isMultiple(of: 2))
                counts.append(h.store.todos.count)
            }
            XCTAssertLessThanOrEqual(counts[11], counts[2], "seed \(seed) piles up \(counts)\n" + h.log.joined(separator: "\n"))
        }
    }
}
