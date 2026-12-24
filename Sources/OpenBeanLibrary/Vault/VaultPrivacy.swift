// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Speech that a note repeats word for word. Summaries and to-dos are none.
public struct VaultQuote: Codable, Sendable, Hashable {
    /// Nil when it can be any recording
    public var recording: UInt32?
    /// When each line was said, in seconds from the start of the recording. Nil when it can be any part of it.
    public var times: [ClosedRange<Double>]?
    /// How many deletions of the recording OpenBean had noted when it wrote the note
    public var deletions: Int

    /// Whether both can repeat the same words. Another transcript can have them a little earlier or later.
    public func shares(_ other: VaultQuote) -> Bool {
        guard recording == nil || other.recording == nil || recording == other.recording else { return false }
        guard let times, let others = other.times else { return true }
        return times.map(ConversationMatching.withDrift).contains { a in
            others.contains { ConversationMatching.shareTime(a.lowerBound, a.upperBound, $0.lowerBound, $0.upperBound) }
        }
    }

    /// All that a note with this id can repeat, for a file whose text OpenBean has no record of
    static func any(in note: String) -> [VaultQuote] {
        if let ref = VaultID.conversation(ofTranscript: note) { return [VaultQuote(recording: ref.recording, times: nil, deletions: 0)] }
        return VaultID.day(ofDiary: note) == nil ? [] : [VaultQuote(recording: nil, times: nil, deletions: 0)]
    }
}

/// The time of one recording whose speech no note may repeat
private struct HiddenTime: Codable, Sendable, Equatable {
    /// When something private was said
    var privateSpans: [ClosedRange<Double>]
    /// The lines that are voice typing
    var dictated: [ClosedRange<Double>]
    /// The lines beside all that which a note can keep. A line there that isn't among them comes from another transcript, which can
    /// have hidden words a little earlier or later.
    var beside: [ClosedRange<Double>]

    /// Nil when the labels are damaged
    init?(_ file: ConversationFile?, _ lines: [ConversationFile.Line], _ dictated: Set<Int>) {
        guard file?.damage == nil else { return nil }
        privateSpans = file?.privateSpans ?? []
        let typed = lines.indices.filter(dictated.contains).map { lines[$0].span }
        self.dictated = typed
        beside = []
        beside = lines.map(\.span).filter { isNearHidden($0) && !typed.contains($0) && !Self.shareTime($0, privateSpans) }
    }

    /// Without a transcript, only the deletion that took it knows which lines stood beside the private ones.
    mutating func keepLines(beside earlier: HiddenTime) {
        beside = earlier.beside.filter { !Self.shareTime($0, privateSpans + dictated) }
    }

    var isEmpty: Bool { privateSpans.isEmpty && dictated.isEmpty }

    func hides(_ quote: VaultQuote) -> Bool {
        guard let times = quote.times else { return !isEmpty }
        return times.contains { isNearHidden($0) && !beside.contains($0) }
    }

    private func isNearHidden(_ time: ClosedRange<Double>) -> Bool {
        let drift = ConversationMatching.drift
        return Self.shareTime((time.lowerBound - drift)...(time.upperBound + drift), privateSpans + dictated)
    }

    static func shareTime(_ time: ClosedRange<Double>, _ others: [ClosedRange<Double>]) -> Bool {
        others.contains { ConversationMatching.shareTime(time.lowerBound, time.upperBound, $0.lowerBound, $0.upperBound) }
    }
}

/// When the speech was said that no note may repeat, for the recordings the user deleted. Their labels are gone, but a note may
/// still have such speech, in any folder OpenBean ever wrote to. So the library keeps these times for good, without any text.
public struct DeletedPrivateTimes: Codable, Sendable, Equatable {
    private struct Deletion: Codable, Sendable, Equatable {
        var recording: UInt32
        /// Nil when the labels couldn't be read. Any part of the recording may have been private then.
        var hidden: HiddenTime?
    }

    /// The oldest first. A recording can come back from the recorder and be deleted again.
    private var deletions: [Deletion] = []

    public init() {}

    /// What was hidden when the recording was deleted the last time
    fileprivate func last(of recording: UInt32) -> HiddenTime? { deletions.last { $0.recording == recording }?.hidden }

    /// All of these had something that no note may repeat.
    fileprivate var recordings: Set<UInt32> { Set(deletions.map(\.recording)) }

    fileprivate func count(of recording: UInt32) -> Int { deletions.count { $0.recording == recording } }

    /// Whether a part of this counted as private when its recording was deleted later
    fileprivate func hides(_ quote: VaultQuote) -> Bool {
        deletions.filter { quote.recording == nil || quote.recording == $0.recording }.dropFirst(quote.deletions).contains { $0.hidden?.hides(quote) ?? true }
    }

    /// Call this before the files of a recording go. `file` is its `segments.json`, `lines` is its transcript, and `dictated` has
    /// the lines that are voice typing.
    ///
    /// Throws when the recording has private time that can't be noted. The user can't delete it then. Any other recording can go,
    /// also when the disk is full.
    public static func willDelete(_ recording: UInt32, _ file: ConversationFile?, lines: [ConversationFile.Line], dictated: Set<Int>,
                                  in library: URL) throws {
        let hidden = HiddenTime(file, lines, dictated)
        guard hidden?.isEmpty != true else { return }
        // A library that never had a destination has no notes to check. One whose destinations can't be listed may have some.
        if let all = try? VaultSync.all(in: library), all.isEmpty { return }
        do {
            var all = try load(in: library)
            all.deletions.append(Deletion(recording: recording, hidden: hidden))
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            try encoder.encode(all).write(to: url(in: library), options: .atomic)
        } catch where file?.holdsPrivate != true {}
    }

    /// Throws when the file is there and can't be read. Nobody knows then what the notes may repeat.
    static func load(in library: URL) throws -> DeletedPrivateTimes {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url(in: library))) }
        catch CocoaError.fileReadNoSuchFile { return DeletedPrivateTimes() }
        catch { throw VaultProblem.lostPrivateTimes }
    }

    static func url(in library: URL) -> URL { library.appendingPathComponent("deleted-private-times.json") }
}

/// Decides which speech a note may repeat: nothing that is private, nothing that was private in a recording the user deleted, and
/// no voice typing. It goes by when something was said, because a new cut can give the same speech to another conversation, and
/// another start hour can give it to another day.
public struct VaultPrivacy: Sendable {
    /// `unknown` when the run didn't look at a recording, or nobody can tell about it right now. The note waits then.
    public enum Verdict: Sendable { case allowed, forbidden, unknown }

    private let deleted: DeletedPrivateTimes
    /// What no note may repeat now
    private var hidden: [UInt32: HiddenTime] = [:]
    /// When something private was said in the recordings that the run only glimpsed at
    private var glimpsed: [UInt32: [ClosedRange<Double>]] = [:]
    /// The recordings whose `hidden` time is complete
    public private(set) var known: Set<UInt32> = []

    public init(_ deleted: DeletedPrivateTimes) { self.deleted = deleted }

    /// Takes in when something private was said, for a recording that the run may never look at. Its notes can't stay then, whatever
    /// they are called and wherever they are. That doesn't tell which speech is allowed: the rest can be voice typing, and an older
    /// transcript can have private words a little earlier or later.
    public mutating func glimpse(at recording: UInt32, _ file: ConversationFile?) {
        guard hidden[recording] == nil, let file, file.damage == nil, file.holdsPrivate else { return }
        glimpsed[recording] = file.privateSpans
    }

    /// Takes in what the library says about a recording now. `dictated` has the lines that are voice typing, and is nil when nobody
    /// can tell. Returns false when nobody can tell what is private.
    public mutating func look(at recording: UInt32, _ file: ConversationFile?, lines: [ConversationFile.Line], dictated: Set<Int>?) -> Bool {
        hidden[recording] = HiddenTime(file, lines, dictated ?? [])
        if lines.isEmpty, let earlier = deleted.last(of: recording) { hidden[recording]?.keepLines(beside: earlier) }
        glimpsed[recording] = nil
        guard hidden[recording] != nil, dictated != nil else { return false }
        known.insert(recording)
        return true
    }

    /// Recordings with private speech or voice typing, including deleted recordings
    var recordingsWithHidden: Set<UInt32> { deleted.recordings.union(glimpsed.keys).union(hidden.filter { !$0.value.isEmpty }.keys) }

    var recordingsWithDictation: Set<UInt32> { Set(hidden.filter { !$0.value.dictated.isEmpty }.keys) }

    /// What a note repeats when it is written now
    public func quote(_ recording: UInt32, _ times: [ClosedRange<Double>]) -> VaultQuote {
        VaultQuote(recording: recording, times: times, deletions: deleted.count(of: recording))
    }

    public func verdict(on quotes: [VaultQuote]) -> Verdict {
        if quotes.contains(where: { q in
            if deleted.hides(q) { return true }
            if let recording = q.recording {
                return hidden[recording]?.hides(q) == true || glimpsed[recording].map { overlaps(q, $0) } == true
            }
            return hidden.values.contains { $0.hides(q) } || glimpsed.values.contains { overlaps(q, $0) }
        }) { return .forbidden }
        return quotes.allSatisfy { $0.recording.map(known.contains) ?? false } ? .allowed : .unknown
    }

    private func overlaps(_ quote: VaultQuote, _ spans: [ClosedRange<Double>]) -> Bool {
        quote.times?.contains { HiddenTime.shareTime($0, spans) } != false
    }
}

public extension ConversationFile.Line {
    /// Some transcripts have lines that end before they start.
    var span: ClosedRange<Double> { start...max(start, end) }
}
