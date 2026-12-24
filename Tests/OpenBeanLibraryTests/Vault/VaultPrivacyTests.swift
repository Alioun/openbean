// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
import Testing

/// A library that has a destination, and recordings with a conversation in every hour
final class VaultPrivacyTests {
    private let library = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-\(UUID().uuidString)")
    private var file: URL { DeletedPrivateTimes.url(in: library) }

    init() throws { try VaultBacklog().save("a", in: library) }

    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.path)
        try? FileManager.default.removeItem(at: library)
    }

    private func delete(_ file: ConversationFile?, lines: [ConversationFile.Line] = [], dictated: Set<Int> = [], recording: UInt32 = 1) throws {
        try DeletedPrivateTimes.willDelete(recording, file, lines: lines, dictated: dictated, in: library)
    }

    /// The hours of the recording that no note may repeat, although nobody has looked at the recording since. Every hour is quoted as
    /// it was before the first deletion, or with `deletions` before.
    private func forbidden(_ recording: UInt32 = 1, after deletions: Int = 0) throws -> [Int] {
        let privacy = try VaultPrivacy(.load(in: library))
        return (0..<4).filter { hour in
            let start = Double(hour) * 3600
            return privacy.verdict(on: [VaultQuote(recording: recording, times: [start + 10...start + 20], deletions: deletions)]) == .forbidden
        }
    }

    private static func line(_ start: Double, _ end: Double) -> ConversationFile.Line { .init(start: start, end: end, text: "Words") }

    // MARK: Deleted recordings

    @Test func `private time counts after its recording is deleted`() throws {
        try delete(VaultFixture.file(.personal, .private, .work, .private))
        #expect(try forbidden() == [1, 3] && forbidden(2) == [])
    }

    @Test func `private time without speech counts too`() throws {
        // Another transcript has no speech in the private time any more.
        let silent = ConversationFile.build([Self.line(0, 60), Self.line(7200, 7260)], recordingStart: Date(timeIntervalSince1970: 0), wallApprox: false,
                                            previous: VaultFixture.file(.personal, .private, .work))
        #expect(!silent.segments.contains(where: \.isPrivate) && silent.holdsPrivate)
        try delete(silent)
        #expect(try forbidden() == [1])
    }

    @Test func `everything counts when the labels can't be read`() throws {
        let broken = library.appendingPathComponent("segments.json")
        try Data("broken".utf8).write(to: broken)
        try delete(ConversationFile.load(broken))
        #expect(try forbidden() == [0, 1, 2, 3])
    }

    @Test func `voice typing counts too`() throws {
        try delete(VaultFixture.file(.personal), lines: [Self.line(0, 60), Self.line(3600, 3660)], dictated: [1])
        #expect(try forbidden() == [1])
    }

    @Test func `a recording that comes back is judged by its labels now`() throws {
        try delete(VaultFixture.file(.private, .personal))
        var privacy = try VaultPrivacy(.load(in: library))
        let times: [ClosedRange<Double>] = [3610...3620, 10...20], old = VaultQuote(recording: 1, times: times, deletions: 0)
        let canTell = privacy.look(at: 1, VaultFixture.file(.personal, .personal), lines: [], dictated: [])
        #expect(canTell)
        let new = privacy.quote(1, times)
        // Nobody knows whether the user wants the old note's words, but they chose the new label.
        #expect(privacy.verdict(on: [old]) == .forbidden && privacy.verdict(on: [new]) == .allowed)
        // The next deletion counts for both.
        try delete(VaultFixture.file(.personal, .private))
        #expect(try forbidden() == [0, 1] && forbidden(after: 1) == [1] && forbidden(after: 2) == [])
    }

    @Test func `a recording without private time leaves no trace`() throws {
        try delete(VaultFixture.file(.personal, .work), lines: [Self.line(0, 60)])
        try delete(nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func `nothing is kept for a library that never had notes elsewhere`() throws {
        try FileManager.default.removeItem(at: VaultSync.states(in: library))
        try delete(VaultFixture.file(.private))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func `private time is noted when nobody can list the destinations`() throws {
        let states = VaultSync.states(in: library)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: states.path)
        try delete(VaultFixture.file(.personal, .private))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: states.path)
        #expect(try forbidden() == [1])
    }

    @Test func `private speech keeps its recording when its times can't be saved`() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: library.path)
        #expect(throws: (any Error).self) { try self.delete(VaultFixture.file(.personal, .private)) }
        // Other recordings can go, because that is how the user frees a full disk.
        try delete(VaultFixture.file(.personal, .work))
        try delete(VaultFixture.file(.personal), lines: [Self.line(0, 60)], dictated: [0])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.path)
        let broken = library.appendingPathComponent("segments.json")
        try Data("broken".utf8).write(to: broken)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: library.path)
        #expect(throws: (any Error).self) { try self.delete(ConversationFile.load(broken)) }
    }

    @Test func `private speech keeps its recording while nobody can read the earlier times`() throws {
        try Data("broken".utf8).write(to: file)
        #expect(throws: VaultProblem.lostPrivateTimes) { try self.delete(VaultFixture.file(.private)) }
        try delete(VaultFixture.file(.personal))
        #expect(try String(contentsOf: file, encoding: .utf8) == "broken")
    }

    // MARK: What is there now

    @Test func `speech at the same time as voice typing stays`() {
        let lines = [Self.line(0, 10), Self.line(4, 20), Self.line(30, 40)]
        var privacy = VaultPrivacy(DeletedPrivateTimes())
        let canTell = privacy.look(at: 1, VaultFixture.file(.personal), lines: lines, dictated: [0, 2])
        #expect(canTell)
        func verdict(_ line: Int) -> VaultPrivacy.Verdict { privacy.verdict(on: [privacy.quote(1, [lines[line].span])]) }
        #expect(verdict(0) == .forbidden && verdict(1) == .allowed && verdict(2) == .forbidden)
    }

    @Test(arguments: [false, true])
    func `a line of an earlier transcript near hidden speech is hidden`(isDeleted: Bool) throws {
        // The first conversation is public and ends right before the private one.
        var file = ConversationFile.build([Self.line(0, 50), Self.line(52, 60)], recordingStart: .distantPast, wallApprox: false, params: .init(maxLength: 55))
        #expect(file.segments.count == 2 && file.setLabel(1, .private, by: "mac"))
        let lines = [Self.line(0, 50), Self.line(52, 60), Self.line(300, 310), Self.line(312, 320)]
        var privacy = try VaultPrivacy(.load(in: library))
        if isDeleted {
            try delete(file, lines: lines, dictated: [3])
            privacy = try VaultPrivacy(.load(in: library))
        } else {
            let canTell = privacy.look(at: 1, file, lines: lines, dictated: [3])
            #expect(canTell)
        }
        func isHidden(_ start: Double, _ end: Double) -> Bool { privacy.verdict(on: [VaultQuote(recording: 1, times: [start...end], deletions: 0)]) == .forbidden }
        #expect(!isHidden(0, 50) && !isHidden(300, 310), "the current transcript has them")
        #expect(isHidden(52, 60) && isHidden(312, 320))
        #expect(isHidden(40, 51) && isHidden(61, 70) && isHidden(301, 311) && isHidden(321, 330), "moved a little since")
        #expect(!isHidden(100, 110) && !isHidden(360, 370))
    }

    /// The recorder still has the audio, so the labels keep the private time without the transcript.
    @Test func `the line before private speech stays when the recording's local copy is deleted`() throws {
        var file = ConversationFile.build([Self.line(0, 50), Self.line(52, 60)], recordingStart: .distantPast, wallApprox: false, params: .init(maxLength: 55))
        _ = file.setLabel(1, .private, by: "mac")
        try delete(file, lines: [Self.line(0, 50), Self.line(52, 60)])
        func hidden(_ file: ConversationFile) throws -> [Bool] {
            var privacy = try VaultPrivacy(.load(in: library))
            let canTell = privacy.look(at: 1, file, lines: [], dictated: [])
            #expect(canTell)
            return [0.0...50, 40...51, 52...60].map { privacy.verdict(on: [VaultQuote(recording: 1, times: [$0], deletions: 0)]) == .forbidden }
        }
        #expect(try hidden(file) == [false, true, true])
        // A label that the user sets later counts.
        _ = file.setLabel(0, .private, by: "mac")
        #expect(try hidden(file) == [true, true, true])
    }

    @Test(arguments: [false, true])
    func `voice typing inside another line is hidden, and the line around it isn't`(isDeleted: Bool) throws {
        // Someone answers at the end of the last line, when the typing was over.
        let lines = [Self.line(0, 20), Self.line(5, 6), Self.line(30, 50), Self.line(40, 41)], dictated: Set = [1, 2]
        if isDeleted { try delete(VaultFixture.file(.personal), lines: lines, dictated: dictated) }
        var privacy = try VaultPrivacy(.load(in: library))
        if !isDeleted { _ = privacy.look(at: 1, VaultFixture.file(.personal), lines: lines, dictated: dictated) }
        func isHidden(_ time: ClosedRange<Double>) -> Bool {
            privacy.verdict(on: [VaultQuote(recording: 1, times: [time], deletions: 0)]) == .forbidden
        }
        #expect(lines.map { isHidden($0.span) } == [false, true, true, false])
        // Another transcript of the same speech
        #expect(isHidden(5.1...6.2) && isHidden(4...8) && isHidden(10...12) && !isHidden(90...95))
    }

    @Test func `one source nobody can tell about makes the note wait, and one that is private is enough`() {
        var privacy = VaultPrivacy(DeletedPrivateTimes())
        let canTell = privacy.look(at: 1, VaultFixture.file(.personal, .private), lines: [], dictated: [])
        #expect(canTell)
        let open = privacy.quote(1, [0...10]), secret = privacy.quote(1, [3600...3610]), other = privacy.quote(2, [0...10])
        #expect(privacy.verdict(on: []) == .allowed && privacy.verdict(on: [open]) == .allowed)
        #expect(privacy.verdict(on: [open, other]) == .unknown && privacy.verdict(on: [other, secret]) == .forbidden)
    }
}
