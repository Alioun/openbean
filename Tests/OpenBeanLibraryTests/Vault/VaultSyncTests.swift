// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultSyncTests {
    let fixture: VaultFixture
    let sync: VaultSync
    let start = Date(timeIntervalSince1970: 1_797_000_000)

    init() throws {
        fixture = try VaultFixture()
        sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
    }

    @Test func `picking a folder writes nothing into it`() async throws {
        let before = VaultFixture.stamps(fixture.vault)
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        #expect(destination.isOn && destination.path == fixture.vault.path)
        #expect(destination.covers(recordingFrom: start) && !destination.covers(recordingFrom: start.addingTimeInterval(-1)))
        #expect(VaultFixture.stamps(fixture.vault) == before)
        await #expect(throws: VaultProblem.missing) {
            try await sync.connect(fixture.home.appendingPathComponent("nothing"), kind: .markdown, names: NoteNames(), since: start)
        }
    }

    @Test func `a vault that moved is found again`() async throws {
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        _ = try await sync.sync(destination) { [VaultFixture.note()] }
        let new = fixture.home.appendingPathComponent("Renamed vault")
        try FileManager.default.moveItem(at: fixture.vault, to: new)
        let result = try await sync.sync(destination) { [VaultFixture.note(summary: "New")] }
        #expect(result.destination.path == new.path)
        #expect(result.report.written == [VaultFixture.path])
        #expect(!FileManager.default.fileExists(atPath: fixture.vault.path))
    }

    @Test func `a vault that is gone gives an error and isn't created`() async throws {
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        try FileManager.default.removeItem(at: fixture.vault)
        await #expect(throws: VaultProblem.missing) { try await sync.sync(destination) { [VaultFixture.note()] } }
        #expect(!FileManager.default.fileExists(atPath: fixture.vault.path))
    }

    @Test func `picking the same folder again goes on with its notes`() async throws {
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        _ = try await sync.sync(first) { [VaultFixture.note()] }
        let other = try VaultFixture()
        #expect(try await sync.connect(other.vault, kind: .obsidian, names: NoteNames(), since: start).id != first.id)
        #expect(try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start).id == first.id)

        let before = VaultFixture.stamps(fixture.vault)
        let again = try await VaultSync(library: fixture.home.appendingPathComponent("library")).reconnect(first, since: start)
        #expect(try await sync.sync(again) { [VaultFixture.note()] }.report == VaultReport())
        #expect(VaultFixture.stamps(fixture.vault) == before)
    }

    @Test func `two destinations never share a folder or its records`() async throws {
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        _ = try await sync.sync(first) { [VaultFixture.note()] }
        await #expect(throws: VaultProblem.alreadyUsed) {
            try await sync.connect(fixture.vault, kind: .markdown, names: NoteNames(), since: start, others: [first])
        }
        let copy = fixture.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: fixture.vault, to: copy)
        #expect(try await sync.connect(copy, kind: .markdown, names: NoteNames(), since: start, others: [first]).id != first.id)
    }
}
