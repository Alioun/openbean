// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultTakenNameTests {
    private typealias F = VaultFixture

    @Test func `an edit that the user takes back is forgotten without its conversation`() throws {
        let f = try F(), own = F.transcript()
        try f.sync([own])
        let text = try #require(f.read(F.transcriptPath))
        try f.write(text.replacing("Hello", with: "Good morning"), to: F.transcriptPath)
        var backlog = VaultBacklog(.init(recordings: [F.recording]))
        func run(_ notes: [VaultNote]) throws {
            backlog.add(.init(recordings: [F.recording]))
            backlog.begin()
            while backlog.next() != nil { backlog.finish(.init(try f.sync(notes), notes: Set(notes.map(\.id)), looked: [F.recording])) }
        }
        try run([own])
        #expect(backlog.edited.keys.contains(F.transcriptPath))
        // A new cut of the recording has no such conversation anymore.
        try run([])
        #expect(backlog.edited.keys.contains(F.transcriptPath))
        try f.write(text, to: F.transcriptPath)
        try run([])
        #expect(backlog.edited.isEmpty)
    }

    @Test func `a file that took the new name first is the user's own`() throws {
        let f = try F(), new = F.transcript("Priya"), list = "- Milk\n- Bread\n"
        try f.sync([F.transcript()])
        try f.sync([new]) { moment, _ in if moment == .checked { try f.write(list, to: new.path) } }
        #expect(f.read(new.path) == list)
        #expect(try f.sync([], isPrivate: true).stillPrivate.isEmpty)
        #expect(f.read(new.path) == list)
        #expect(f.read(F.transcriptPath) == nil)
    }

    @Test(arguments: [VaultWriter.Moment.recorded, .checked])
    func `a note that the user moves to the new name first stays known`(_ stop: VaultWriter.Moment) throws {
        let f = try F(), new = F.transcript("Priya"), text = "Hello Priya\n"
        try f.sync([F.transcript()])
        try f.sync([new]) { moment, _ in
            guard moment == stop, f.read(F.transcriptPath) != nil else { return }
            try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.transcriptPath))
            try f.write(text, to: new.path)
        }
        #expect(try Array(f.sync([], isPrivate: true).stillPrivate.keys) == [new.path])
        #expect(f.read(new.path) == text)
    }
}
