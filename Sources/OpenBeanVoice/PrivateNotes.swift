// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary

public extension NoteTemplate {
    /// What a note says in place of a private transcript
    struct PrivateNotice: Sendable {
        public var transcript: String
        /// Added when the conversation has no summary either
        public var noSummary: String

        public init(transcript: String, noSummary: String) {
            self.transcript = transcript
            self.noSummary = noSummary
        }
    }

    /// The conversations of a recording note, and the lines the note leaves out.
    ///
    /// When nobody can tell which lines are private, the whole transcript stays out. `unsummarized` are the conversations no
    /// summary covers.
    static func sections(file: ConversationFile?, lines: [ConversationFile.Line], start: Date, end: Date,
                         unsummarized: Set<Int>, notice: PrivateNotice) -> (sections: [Section], excluded: Set<Int>) {
        guard let file else { return ([], []) }
        guard !file.holdsPrivate || file.isCut(from: lines) else {
            return ([Section(lines: lines.indices, start: start, end: end, notice: notice.transcript)], Set(lines.indices))
        }
        // A public conversation can hold lines dictated at a private time
        var excluded = file.privateLines(in: lines)
        let sections = file.segments.map { c in
            var section = Section(lines: c.lines, start: c.wallStart, end: c.wallEnd, approximate: c.wallApprox, title: c.summary?.title)
            if !Routing.standard(.transcript, to: .markdown, label: c.label?.value, overheard: c.overheard) {
                excluded.formUnion(c.lines)
                section.notice = unsummarized.contains(c.uid) ? "\(notice.transcript) \(notice.noSummary)" : notice.transcript
            }
            return section
        }
        return (sections, excluded)
    }
}

public extension NoteRules {
    /// A transcript line or a marked quote as OpenBean writes it into a note, with its time
    struct Quote: Sendable, Hashable {
        let stamp: String
        let text: String

        /// A line of a recording note
        public init(_ line: TimedLine) {
            stamp = "[\(Summarizer.clock(line.start))]"
            text = trimmed(line.text)
        }

        /// A mark of a diary note
        public init(_ mark: DiaryMark, timeZone: TimeZone = .current) {
            stamp = DiaryNote.stamp(mark, timeZone)
            text = trimmed(mark.quote.joined(separator: " "))
        }

        /// A transcript line in every wording a note may have it: before and after the word list, with and without filler
        /// words and sounds. A note keeps the wording of the settings it was written with.
        public static func all(_ line: TranscriptSegment) -> [Quote] {
            [line.text, line.raw ?? line.text].flatMap { [$0, TranscriptCleaner.cached($0)] }
                .flatMap { [$0, line.annotatedText($0)] }.map { Quote(TimedLine(start: line.start, text: $0)) }
        }
    }

    /// Whether a note still quotes a private conversation, because the user edited it or OpenBean couldn't rewrite it.
    /// `now` is what OpenBean would write into it today.
    ///
    /// Words with their time in front, as OpenBean writes a line or a mark, count however short they are. Without it a short
    /// line such as "Yes, sure" counts only as a line of its own or as a sentence of a marked quote. Words that a public line
    /// has too count only with their time. What `now` has never counts, because a notice, a heading or an allowed summary may
    /// have the same words.
    ///
    /// A new transcription may have changed every word and moved it a little. So a row with the time of a private mark in front,
    /// or a time near `privateTimes` (seconds into the recording), counts whatever it says, unless a public line has that time.
    /// A public mark may have quoted a sentence that is private now, so its quote counts when it isn't what the mark quotes today.
    static func holds(note: String, now: String, private quotes: [Quote], others: [Quote],
                      privateTimes: [ClosedRange<Double>]) -> Bool {
        let own = Set(quotes.filter { !$0.text.isEmpty })
        let publicAt = Dictionary(grouping: others, by: \.stamp)
        /// The note without what stands between a time and its words: the flags of a marked line, the link of a mark, and in
        /// the second copy the speaker
        func timed(_ s: String) -> [String] {
            let s = s.replacing(#/ ⚑(?: \[[\d:]+\])+/#, with: "").replacing(#/(\*\*~?\d\d:\d\d\*\*).*\R\s*> /#) { "\($0.1) " }
            return [s, s.replacing(#/(\[[\d:]+\] ).+? · /#) { $0.1 }]
        }
        let written = timed(note), allowed = timed(now)
        if own.contains(where: { q in
            let words = "\(q.stamp) \(q.text)"
            return written.contains { $0.contains(words) } && !allowed.contains { $0.contains(words) }
                && !publicAt[q.stamp, default: []].contains { $0.text.contains(q.text) }
        }) { return true }

        func rows(_ s: String) -> [String] { s.split(whereSeparator: \.isNewline).map { trimmed(String($0)) } }
        // Row by row: a second copy of an allowed row isn't OpenBean's
        func rest(of note: String, without now: String) -> [String] {
            var left = rows(now).reduce(into: [:]) { $0[$1, default: 0] += 1 }
            return rows(note).filter { row in
                guard let n = left[row], n > 0 else { return true }
                left[row] = n - 1
                return false
            }
        }
        let marked = Set(quotes.map(\.stamp).filter { $0.hasPrefix("**") })
        if rest(of: written[0], without: allowed[0]).contains(where: { row in
            guard let found = row.prefixMatch(of: #/(?:[-*>] +)*(\*\*~?\d\d:\d\d\*\*|\[[\d:]+\]) +(?=[^·\s])/#) else { return false }
            let stamp = String(found.1), said = row[found.range.upperBound...]
            if let open = publicAt[stamp] { return stamp.hasPrefix("**") && !open.contains { $0.text.contains(said) } }
            return marked.contains(stamp) || seconds(stamp).map { t in
                privateTimes.contains { $0.lowerBound - ConversationMatching.drift <= t && t <= $0.upperBound + ConversationMatching.drift }
            } ?? false
        }) { return true }

        let rest = rest(of: note, without: now)
        let text = rest.joined(separator: "\n")
        func hasSentence(_ s: String, _ t: String) -> Bool { " \(s) ".contains(" \(t) ") }
        return Set(own.map(\.text)).subtracting(others.map(\.text)).contains { t in
            rest.contains(t) || rest.contains("> \(t)")
                || t.utf8.count >= 15 && text.contains(t) && !others.contains { $0.text.contains(t) }
                || rest.contains { $0.hasPrefix("> ") && hasSentence($0, t) } && !others.contains { hasSentence($0.text, t) }
        }
    }

    /// The time in a stamp that `Summarizer.clock` wrote
    private static func seconds(_ stamp: String) -> Double? {
        guard stamp.hasPrefix("[") else { return nil }
        let parts = stamp.dropFirst().dropLast().split(separator: ":").map { Double($0) }
        guard 2...3 ~= parts.count, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    /// The notes that stay in the record next to `current`. One is forgotten only when its folder is there without it: the
    /// note may be on a drive that isn't connected now.
    static func earlier(_ paths: [String], besides current: String) -> [String] {
        let fm = FileManager.default
        return paths.filter { path in
            path != current
                && (fm.fileExists(atPath: path) || (try? fm.contentsOfDirectory(atPath: (path as NSString).deletingLastPathComponent)) == nil)
        }
    }

    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}
