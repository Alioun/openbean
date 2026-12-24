// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultDisplacedSaveTests {
    typealias F = VaultFixture
    private let start = Date(timeIntervalSince1970: 1_798_500_000)
    private let day: TimeInterval = 86_400

    @Test(arguments: [false, true])
    func aPublishedFileTakenBackStillAcceptsEditorSaves(stopping: Bool) throws {
        let f = try F(), note = F.transcript()
        try f.sync([note])
        let next = F.transcript(text: "[10:15:02] Priya: A new transcript")
        var editor: FileHandle?
        defer { try? editor?.close() }
        try f.sync([next]) { moment, _ in
            if moment == .checked { try f.edit(note.path) { _ in "Racing save" } }
            if moment == .exchanged {
                editor = try FileHandle(forWritingTo: f.vault.appendingPathComponent(note.path))
                if stopping { throw F.Stop() }
            }
        }
        if stopping { try f.sync([next]) }
        try #require(f.read(note.path) == "Racing save")
        try F.save("Save through the other editor", through: #require(editor))
        ReplacedFiles(state: f.state).purge(at: .now)
        #expect(f.kept.contains("Save through the other editor"))
    }

    @Test(arguments: [false, true])
    func aCopiedLibraryCleansItsOwnDisplacement(originalPresent: Bool) throws {
        let f = try F(), files = FileManager.default
        let store = ReplacedFiles(state: f.state)
        try f.write("First save")
        let original = f.vault.appendingPathComponent(F.path)
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        try store.keep(original, from: F.path, at: start)
        try F.save("Late save", through: editor)
        let copy = f.home.appendingPathComponent("Restored library")
        try files.copyItem(at: f.state, to: copy)
        if !originalPresent { try files.removeItem(at: f.state) }
        let before = F.stamps(f.state)
        let restored = ReplacedFiles(state: copy)
        restored.purge(at: start.addingTimeInterval(day))
        #expect(Set(F.files(restored.folder).values) == ["First save", "Late save"])
        restored.purge(at: start.addingTimeInterval(65 * day))
        #expect(F.files(restored.folder).isEmpty)
        #expect(F.stamps(f.state) == before)
    }

    @Test(arguments: [false, true])
    func aLateSaveCannotChangeTheVersionOfAnUntouchedNote(external: Bool) throws {
        let f = try F()
        let holding = f.home.appendingPathComponent("Holding")
        let store = ReplacedFiles(state: f.state) { _, _ in
            guard external else { return nil }
            try FileManager.default.createDirectory(at: holding, withIntermediateDirectories: false)
            return holding
        }
        try f.write("Published text")
        let original = f.vault.appendingPathComponent(F.path)
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        try store.keep(original, from: F.path, at: .now)
        try F.save("Late save", through: editor)
        store.purge(at: .now)
        #expect(f.kept == ["Late save", "Published text"])
    }

    @Test func aLocalHeldFileWithoutARecordIsSavedAndRetired() throws {
        let f = try F(), files = FileManager.default
        let store = ReplacedFiles(state: f.state), held = f.state.appendingPathComponent(".held-files")
        try f.write("Original")
        try store.keep(f.vault.appendingPathComponent(F.path), from: F.path, at: start)
        let file = try heldFile(in: held, text: "Original")
        try Data("Save from an incomplete backup".utf8).write(to: file)
        try files.removeItem(at: f.state.appendingPathComponent(".held-displacements"))
        store.purge(at: start.addingTimeInterval(day))
        #expect(F.files(held).isEmpty)
        #expect(f.kept == ["Original", "Save from an incomplete backup"])
        store.purge(at: start.addingTimeInterval(32 * day))
        #expect(f.kept.isEmpty)
    }

    enum HiddenFile: CaseIterable {
        case prepared, recorded, checked, declined, restoredStage, exchanged, exchangedThenStopped
        case takenBack, stoppedBeforeTakingBack, restoredAfterSettlement
    }

    @Test(arguments: HiddenFile.allCases)
    func onlyAnUnpublishedUnchangedStageCanBeDiscarded(_ situation: HiddenFile) throws {
        let f = try F(), note = F.transcript()
        try f.sync([note])
        let next = F.transcript(text: "[10:15:02] Priya: A new transcript")
        var hidden: (path: String, text: String)?
        func rememberHidden() throws {
            let path = try #require(f.hidden.first)
            hidden = (path, try #require(f.read(path)))
        }
        try f.sync([next]) { moment, _ in
            switch (situation, moment) {
            case (.prepared, .prepared), (.recorded, .recorded), (.checked, .checked):
                try rememberHidden()
                throw F.Stop()
            case (.declined, .recorded), (.restoredStage, .recorded):
                try rememberHidden()
                if situation == .restoredStage, let hidden { try f.write(hidden.text, to: hidden.path) }
                try f.write("Saved before the check", to: note.path)
            case (.exchanged, .exchanged), (.exchangedThenStopped, .exchanged), (.restoredAfterSettlement, .exchanged):
                try rememberHidden()
                if situation == .exchangedThenStopped { throw F.Stop() }
            case (.takenBack, .checked), (.stoppedBeforeTakingBack, .checked):
                try f.edit(note.path) { _ in "Saved after the check" }
            case (.takenBack, .exchanged), (.stoppedBeforeTakingBack, .exchanged):
                hidden = (try #require(f.hidden.first), try #require(f.read(note.path)))
                if situation == .stoppedBeforeTakingBack { throw F.Stop() }
            default: break
            }
        }
        let recorded = try #require(hidden)
        if situation == .restoredAfterSettlement { try f.write("Save restored after settlement", to: recorded.path) }
        try f.sync([next])
        #expect(f.hidden.isEmpty)
        #expect(f.kept.contains(recorded.text) == (situation != .declined))
        if situation == .restoredAfterSettlement { #expect(f.kept.contains("Save restored after settlement")) }
    }

    @Test(arguments: [false, true])
    func aDay29EditRestartsTheDisplacedFilesThirtyDays(external: Bool) throws {
        try checkRetention(external: external, late: "Late save")
    }

    @Test(arguments: [false, true])
    func aDay29SaveOfIdenticalBytesKeepsTheDisplacedFile(external: Bool) throws {
        try checkRetention(external: external, late: "First save")
    }

    private func checkRetention(external: Bool, late: String) throws {
        let f = try F(), files = FileManager.default
        let holding = f.home.appendingPathComponent("Holding")
        let store = ReplacedFiles(state: f.state) { _, _ in
            guard external else { return nil }
            try FileManager.default.createDirectory(at: holding, withIntermediateDirectories: false)
            return holding
        }
        try f.write("First save")
        let original = f.vault.appendingPathComponent(F.path)
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        try store.keep(original, from: F.path, at: start)
        let held = try heldFile(in: external ? holding : f.state.appendingPathComponent(".held-files"), text: "First save")
        try F.save(late, through: editor)
        try files.setAttributes([.modificationDate: start.addingTimeInterval(29 * day)], ofItemAtPath: held.path)

        store.purge(at: start.addingTimeInterval(31 * day))
        #expect(files.fileExists(atPath: held.path))
        #expect(try String(contentsOf: held, encoding: .utf8) == late)
        if late != "First save" { #expect(f.kept.contains(late)) }
        store.purge(at: start.addingTimeInterval(62 * day))
        #expect(!files.fileExists(atPath: held.path))
        #expect(f.kept.isEmpty)
    }

    private func heldFile(in directory: URL, text: String) throws -> URL {
        let path = try #require(F.files(directory).first { $0.value == text }?.key)
        return directory.appendingPathComponent(path)
    }

    @Test(arguments: [false, true])
    func aSaveBetweenReadingAndRetiringKeepsTheDisplacedFile(external: Bool) throws {
        let f = try F(), files = FileManager.default
        let holding = f.home.appendingPathComponent("Holding")
        let store = ReplacedFiles(state: f.state) { _, _ in
            guard external else { return nil }
            try FileManager.default.createDirectory(at: holding, withIntermediateDirectories: false)
            return holding
        }
        try f.write("First save")
        let original = f.vault.appendingPathComponent(F.path)
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        try store.keep(original, from: F.path, at: start)
        let held = try heldFile(in: external ? holding : f.state.appendingPathComponent(".held-files"), text: "First save")
        let at = start.addingTimeInterval(31 * day)
        var saved = false
        store.purge(at: at) {
            try F.save("Save during retirement", through: editor)
            try files.setAttributes([.modificationDate: at], ofItemAtPath: held.path)
            saved = true
        }
        #expect(saved)
        #expect(try String(contentsOf: held, encoding: .utf8) == "Save during retirement")
        #expect(f.kept.contains("Save during retirement"))
        store.purge(at: start.addingTimeInterval(62 * day))
        #expect(!files.fileExists(atPath: held.path))
        #expect(f.kept.isEmpty)
    }

    enum Version: CaseIterable { case missing, present }

    @Test(arguments: Version.allCases)
    func aMovedLibraryKeepsAnIdenticalLateSave(_ version: Version) throws {
        let f = try F(), files = FileManager.default
        let late = "Late user save"
        let store = ReplacedFiles(state: f.state)
        try f.write("First user save")
        let editor = try FileHandle(forWritingTo: f.vault.appendingPathComponent(F.path))
        try store.keep(f.vault.appendingPathComponent(F.path), from: F.path, at: start)
        try F.save(late, through: editor)
        let held = f.state.appendingPathComponent(".held-files")
        let heldPath = try #require(F.files(held).first { $0.value == late }?.key)
        try files.setAttributes([.modificationDate: start.addingTimeInterval(day)], ofItemAtPath: held.appendingPathComponent(heldPath).path)
        store.purge(at: start.addingTimeInterval(day))
        try #require(f.kept.contains(late))
        try F.save(late, through: editor)
        try files.setAttributes([.modificationDate: start.addingTimeInterval(29 * day)], ofItemAtPath: held.appendingPathComponent(heldPath).path)
        let restored = f.home.appendingPathComponent("Restored")
        try files.copyItem(at: f.state, to: restored)
        try editor.close()
        try files.removeItem(at: f.state)
        #expect(F.files(restored.appendingPathComponent(".held-files")).values.contains(late))
        let copy = ReplacedFiles(state: restored)
        if version == .missing {
            let path = try #require(F.files(copy.folder).first { $0.value == late }?.key)
            let directory = try #require(path.split(separator: "/").first)
            try files.removeItem(at: copy.folder.appendingPathComponent(String(directory)))
        }
        let now = start.addingTimeInterval(32 * day)
        let restoredFile = restored.appendingPathComponent(".held-files").appendingPathComponent(heldPath)
        let savedTime = try #require(try files.attributesOfItem(atPath: restoredFile.path)[.modificationDate] as? Date)
        #expect(savedTime == start.addingTimeInterval(29 * day))
        copy.purge(at: now)
        let recovered = F.files(copy.folder)
        #expect(F.files(restored.appendingPathComponent(".held-files")).isEmpty)
        #expect(recovered.values.filter { $0 == late }.count == 1)
        // OpenBean first sees the save on day 32.
        copy.purge(at: start.addingTimeInterval(61 * day))
        #expect(F.files(copy.folder).values.contains(late))
        copy.purge(at: start.addingTimeInterval(63 * day))
        #expect(F.files(copy.folder).isEmpty)
    }

    /// The second save changes no text. Its version still has to outlive the next save by 30 days.
    @Test(arguments: [false, true])
    func savingTheSameTextAgainRenewsItsVersion(external: Bool) throws {
        let f = try F(), files = FileManager.default, stub = f.home.appendingPathComponent("Holding")
        let store = ReplacedFiles(state: f.state) { _, _ in
            guard external else { return nil }
            try FileManager.default.createDirectory(at: stub, withIntermediateDirectories: false)
            return stub
        }
        let original = f.vault.appendingPathComponent(F.path)
        try f.write("Initial")
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        try store.keep(original, from: F.path, at: start)
        let root = external ? stub : f.state.appendingPathComponent(".held-files")
        let held = root.appendingPathComponent(try #require(F.files(root).keys.first))
        for (text, age) in [("First edit", 1.0), ("First edit", 29), ("Second edit", 33)] {
            let now = start.addingTimeInterval(age * day)
            try F.save(text, through: editor)
            try files.setAttributes([.modificationDate: now], ofItemAtPath: held.path)
            store.purge(at: now)
            store.purge(at: now.addingTimeInterval(3 * day))
        }
        #expect(Set(f.kept) == ["First edit", "Second edit"])
        store.purge(at: start.addingTimeInterval(60 * day))
        #expect(Set(f.kept) == ["Second edit"])
    }

    enum Start: CaseIterable { case kept, stoppedBeforeMove, stoppedAfterMove }
    enum Event: CaseIterable {
        case save, secondSave, identicalSave, futureSave, oldSave, cleanupWithSave, cleanupWithOldSave, copyLibrary, copyWithoutLatestVersion, moveLibrary
        case run, day1, day29, day31, day62, cleanup, away, back, rename, systemRemoves

        var day: Int? {
            switch self {
            case .day1: 1
            case .day29: 29
            case .day31: 31
            case .day62: 62
            default: nil
            }
        }
    }

    @Test(arguments: [false, true], Start.allCases)
    func threeEventsPreserveExactlyTheUnexpiredSaves(external: Bool, opening: Start) throws {
        for first in Event.allCases {
            for second in Event.allCases where second != first {
                for third in Event.allCases where third != first && third != second {
                    try check([first, second, third], external: external, opening: opening)
                }
            }
        }
    }

    private struct Saves {
        var archived: [String: Int]
        var held: String?
        var observed = "Initial"
        var age = 0
        var savedOn = 0
        var date = 0
        var observedDate = 0
        var available = true
        var restored = false

        /// `late` is a save right before the cleanup deletes the file.
        mutating func scan(late: String? = nil, date lateDate: Int = 0) {
            if available, let text = held {
                // The 30 days begin when OpenBean first sees the save, whatever date the file has.
                let isNew = text != observed || date != observedDate
                if isNew { savedOn = age }
                if restored {
                    if savedOn + 30 >= age { archived[text] = max(savedOn, archived[text] ?? 0) }
                    held = late
                } else if isNew {
                    archived[text] = age
                    (observed, observedDate) = (text, date)
                } else if savedOn + 30 < age { held = late }
                if let late, held == late {
                    archived[late] = age
                    (savedOn, date) = (age, lateDate)
                    (observed, observedDate) = (late, date)
                }
            }
            archived = archived.filter { $0.value + 30 >= age }
        }
    }

    private func check(_ events: [Event], external: Bool, opening: Start) throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent("openbean-displacement-\(UUID())").resolvingSymlinksInPath()
        let vault = home.appendingPathComponent("Vault")
        var state = home.appendingPathComponent("State")
        let stub = home.appendingPathComponent("Holding"), original = vault.appendingPathComponent(F.path)
        try files.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: home) }
        let store = ReplacedFiles(state: state) { _, _ in
            guard external else { return nil }
            try FileManager.default.createDirectory(at: stub, withIntermediateDirectories: false)
            return stub
        }
        try Data("Initial".utf8).write(to: original)
        try files.setAttributes([.modificationDate: start], ofItemAtPath: original.path)
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        do {
            try store.keep(original, from: F.path, at: start, afterMove: {
                if opening == .stoppedAfterMove { throw F.Stop() }
            }, beforeMove: {
                if opening == .stoppedBeforeMove { throw F.Stop() }
            })
        } catch is F.Stop {}
        var saved = Saves(archived: ["Initial": 0], held: opening == .stoppedBeforeMove ? nil : "Initial")
        let local = state.appendingPathComponent(".held-files")
        var directory = external ? stub : try #require(files.contentsOfDirectory(at: local, includingPropertiesForKeys: nil).first)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        let name = external ? "note.md" : F.path
        for event in events + [.back, .cleanup] {
            if let age = event.day { saved.age = max(saved.age, age) }
            let now = start.addingTimeInterval(Double(saved.age) * day)
            let held = directory.appendingPathComponent(name)
            let context = Comment(rawValue: "\(opening), other disk \(external), \(events), through \(event)")
            switch event {
            case .save, .secondSave, .identicalSave, .futureSave, .oldSave:
                guard saved.available && (!saved.restored && saved.held != nil || opening == .stoppedBeforeMove) else { continue }
                if event == .secondSave {
                    saved.scan()
                    ReplacedFiles(state: state).purge(at: now)
                    guard saved.held != nil || opening == .stoppedBeforeMove else { continue }
                }
                let text = event == .identicalSave ? saved.held ?? "Initial" : "\(event) on day \(saved.age)"
                let target = opening == .stoppedBeforeMove ? original : held
                try F.save(text, through: editor)
                let date = event == .futureSave ? saved.age + 365 : event == .oldSave ? saved.date : saved.age
                try files.setAttributes([.modificationDate: start.addingTimeInterval(Double(date) * day)], ofItemAtPath: target.path)
                if saved.held != nil { (saved.held, saved.date) = (text, date) }
            case .run, .cleanup, .cleanupWithSave, .cleanupWithOldSave:
                let late = "\(event) on day \(saved.age)"
                let savesLate = event == .cleanupWithSave || event == .cleanupWithOldSave
                let date = event == .cleanupWithOldSave ? saved.date : saved.age
                saved.scan(late: savesLate ? late : nil, date: date)
                if savesLate {
                    ReplacedFiles(state: state).purge(at: now) {
                        let other = try FileHandle(forWritingTo: held)
                        defer { try? other.close() }
                        try F.save(late, through: other)
                        try files.setAttributes([.modificationDate: start.addingTimeInterval(Double(date) * day)], ofItemAtPath: held.path)
                    }
                } else if event == .run {
                    var writer = try VaultWriter(root: vault, kind: .markdown, state: state)
                    writer.clock = { now }
                    _ = try writer.sync([], under: F.privacy(), during: VaultGate().pass())
                } else {
                    ReplacedFiles(state: state).purge(at: now)
                }
                if saved.available {
                    #expect((try? String(contentsOf: held, encoding: .utf8)) == saved.held, context)
                    let metadata = try files.contentsOfDirectory(atPath: state.appendingPathComponent(".held-displacements").path)
                    #expect(metadata.count == (saved.held == nil ? 0 : 1), context)
                }
                let actual = F.files(ReplacedFiles(state: state).folder)
                #expect(Set(actual.values) == Set(saved.archived.keys), context)
                #expect(actual.count == saved.archived.count, context)
            case .copyLibrary, .copyWithoutLatestVersion:
                guard !external, saved.available else { continue }
                if event == .copyWithoutLatestVersion {
                    guard saved.held == saved.observed, saved.archived[saved.observed] != nil else { continue }
                }
                let copied = home.appendingPathComponent("Copy")
                defer { try? files.removeItem(at: copied) }
                try files.copyItem(at: state, to: copied)
                let before = F.stamps(state)
                let copy = ReplacedFiles(state: copied)
                if event == .copyWithoutLatestVersion {
                    let version = try #require(F.files(copy.folder).first { $0.value == saved.observed }?.key)
                    let directory = try #require(version.split(separator: "/").first)
                    try files.removeItem(at: copy.folder.appendingPathComponent(String(directory)))
                }
                var expected = saved
                expected.restored = true
                if event == .copyWithoutLatestVersion { expected.archived[saved.observed] = nil }
                expected.scan()
                copy.purge(at: now)
                #expect(Set(F.files(copy.folder).values) == Set(expected.archived.keys), context)
                #expect(F.files(copied.appendingPathComponent(".held-files")).isEmpty, context)
                copy.purge(at: now.addingTimeInterval(31 * day))
                #expect(F.files(copy.folder).isEmpty, context)
                #expect(F.stamps(state) == before, context)
            case .moveLibrary where saved.available:
                let moved = home.appendingPathComponent("Moved")
                try files.copyItem(at: state, to: moved)
                try files.removeItem(at: state)
                if !external {
                    directory = moved.appendingPathComponent(".held-files").appendingPathComponent(directory.lastPathComponent)
                    saved.restored = true
                }
                state = moved
            case .away, .back:
                saved.available = event == .back
                if files.fileExists(atPath: directory.path) {
                    try files.setAttributes([.posixPermissions: saved.available ? 0o700 : 0], ofItemAtPath: directory.path)
                }
            case .rename where saved.available:
                if external {
                    guard files.fileExists(atPath: directory.path) else { continue }
                    let renamed = home.appendingPathComponent("Renamed")
                    try files.moveItem(at: directory, to: renamed)
                    directory = renamed
                } else {
                    let renamed = home.appendingPathComponent("Renamed")
                    try files.moveItem(at: state, to: renamed)
                    directory = renamed.appendingPathComponent(".held-files").appendingPathComponent(directory.lastPathComponent)
                    state = renamed
                }
            case .systemRemoves where saved.available && saved.held != nil:
                try files.removeItem(at: held)
                saved.held = nil
            default: break
            }
        }
    }

    @Test(arguments: [false, true])
    func aRenamedVolumeStillProvidesTheLateSave(renameBeforeCleanup: Bool) throws {
        let f = try F(), files = FileManager.default
        let holding = f.home.appendingPathComponent("Old volume name")
        let renamed = f.home.appendingPathComponent("New volume name")
        let store = ReplacedFiles(state: f.state) { _, _ in
            try FileManager.default.createDirectory(at: holding, withIntermediateDirectories: false)
            return holding
        }
        try f.write("First save")
        let original = f.vault.appendingPathComponent(F.path)
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        try store.keep(original, from: F.path, at: start)
        try F.save("Late save", through: editor)
        let held = try heldFile(in: holding, text: "Late save")
        try files.setAttributes([.modificationDate: start.addingTimeInterval(day)], ofItemAtPath: held.path)
        let nextDay = start.addingTimeInterval(day)
        if renameBeforeCleanup {
            ReplacedFiles(state: f.state).purge(at: nextDay)
        } else {
            try files.moveItem(at: holding, to: renamed)
            var writer = try f.writer()
            writer.clock = { nextDay }
            _ = try writer.sync([], under: F.privacy(), during: VaultGate().pass())
        }
        #expect(f.kept.contains("Late save"))
        if renameBeforeCleanup { try files.moveItem(at: holding, to: renamed) }
        ReplacedFiles(state: f.state).purge(at: start.addingTimeInterval(62 * day))
        #expect(F.files(renamed).isEmpty)
        #expect(f.kept.isEmpty)
    }

    @Test(arguments: [false, true])
    func anotherFileIsLeftOutsideTheStoreAndArchivedInsideIt(external: Bool) throws {
        let f = try F(), files = FileManager.default
        let holding = f.home.appendingPathComponent("Holding")
        let store = ReplacedFiles(state: f.state) { _, _ in
            guard external else { return nil }
            try FileManager.default.createDirectory(at: holding, withIntermediateDirectories: false)
            return holding
        }
        try f.write("First save")
        try store.keep(f.vault.appendingPathComponent(F.path), from: F.path, at: start)
        let held = try heldFile(in: external ? holding : f.state.appendingPathComponent(".held-files"), text: "First save")
        try Data("Another file".utf8).write(to: held, options: .atomic)
        store.purge(at: start.addingTimeInterval(31 * day))
        if external {
            #expect(try String(contentsOf: held, encoding: .utf8) == "Another file")
        } else {
            #expect(!files.fileExists(atPath: held.path))
            #expect(f.kept == ["Another file"])
        }
        let records = f.state.appendingPathComponent(".held-displacements")
        #expect(try files.contentsOfDirectory(atPath: records.path).isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENBEAN_TEST_DISK"] != nil), arguments: [false, true])
    func anEditorOnAnExternalVolumeKeepsItsOpenFile(removing: Bool) throws {
        guard let mount = ProcessInfo.processInfo.environment["OPENBEAN_TEST_DISK"] else { return }
        let f = try F(), root = URL(fileURLWithPath: mount).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let note = F.transcript()
        var writer = try VaultWriter(root: root, kind: .markdown, state: f.state)
        _ = try writer.sync([note], under: F.privacy(), during: VaultGate().pass())
        let file = root.appendingPathComponent(note.path)
        let editor = try FileHandle(forWritingTo: file)
        defer { try? editor.close() }
        let next = F.transcript(text: "[10:15:02] Priya: A new transcript")
        _ = try writer.sync(removing ? [] : [next], under: F.privacy(isPrivate: removing), during: VaultGate().pass())
        #expect(F.files(root)[note.path]?.contains("A new transcript") == (removing ? nil : true))
        try F.save("Late save on a different volume", through: editor)
        ReplacedFiles(state: f.state).purge(at: .now)
        #expect(f.kept.contains("Late save on a different volume"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENBEAN_TEST_DISK_REMOUNT"] != nil))
    func theLateSaveSurvivesUnmountingAndRenamingAnAPFSImage() throws {
        let env = ProcessInfo.processInfo.environment
        let mount = try #require(env["OPENBEAN_TEST_DISK"]), nextMount = try #require(env["OPENBEAN_TEST_DISK_REMOUNT"])
        let files = FileManager.default, f = try F()
        let parent = URL(fileURLWithPath: mount).deletingLastPathComponent().resolvingSymlinksInPath()
        try #require(["/tmp", "/private/tmp"].contains(parent.deletingLastPathComponent().path))
        try #require(parent.lastPathComponent.hasPrefix("openbean-disk-"))
        try #require(URL(fileURLWithPath: nextMount).deletingLastPathComponent().resolvingSymlinksInPath().path == parent.path)
        func diskutil(_ arguments: [String]) throws -> Data {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
            process.arguments = arguments
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0, Comment(rawValue: String(decoding: data, as: UTF8.self)))
            return data
        }
        let info = try diskutil(["info", "-plist", mount])
        let properties = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any]
        let mounted = try #require(properties?["MountPoint"] as? String)
        try #require(mounted == mount || mounted == "/private" + mount)
        let device = try #require(properties?["DeviceIdentifier"] as? String)
        let name = "OpenBean-\(UUID().uuidString)"
        let original = URL(fileURLWithPath: mount).appendingPathComponent(name)
        defer { try? files.removeItem(at: URL(fileURLWithPath: nextMount).appendingPathComponent(name)) }
        try Data("Before the move".utf8).write(to: original)
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        let store = ReplacedFiles(state: f.state)
        try store.keep(original, from: F.path, at: start)
        try F.save("Late save on a renamed APFS volume", through: editor)
        let lastSave = start.addingTimeInterval(29 * day)
        let times = Array(repeating: timeval(tv_sec: Int(lastSave.timeIntervalSince1970), tv_usec: 0), count: 2)
        try #require(futimes(editor.fileDescriptor, times) == 0)
        try editor.close()

        _ = try diskutil(["unmount", device])
        let day31 = start.addingTimeInterval(31 * day)
        store.purge(at: day31)
        #expect(f.kept.isEmpty)
        _ = try diskutil(["mount", "-mountPoint", nextMount, device])
        _ = try diskutil(["rename", device, name])
        store.purge(at: day31)
        #expect(f.kept == ["Late save on a renamed APFS volume"])
        store.purge(at: start.addingTimeInterval(62 * day))
        #expect(f.kept.isEmpty)
        let records = f.state.appendingPathComponent(".held-displacements")
        #expect(try files.contentsOfDirectory(atPath: records.path).isEmpty)
    }

    @Test(arguments: [false, true])
    func aDay29SaveIsRecoveredBeforeTheDisplacedFileExpires(takesDiskAway: Bool) throws {
        let f = try F(), files = FileManager.default
        let holding = f.home.appendingPathComponent("Same volume")
        let store = ReplacedFiles(state: f.state) { _, _ in
            try FileManager.default.createDirectory(at: holding, withIntermediateDirectories: false)
            return holding
        }
        let start = Date(timeIntervalSince1970: 1_798_500_000), day: TimeInterval = 86_400
        let original = f.vault.appendingPathComponent(F.path)
        try f.write("First user save")
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        try store.keep(original, from: F.path, at: start)
        try F.save("Late user save", through: editor)
        let held = try #require(try files.contentsOfDirectory(at: holding, includingPropertiesForKeys: nil).first)
        try files.setAttributes([.modificationDate: start.addingTimeInterval(29 * day)], ofItemAtPath: held.path)
        if takesDiskAway { try files.setAttributes([.posixPermissions: 0], ofItemAtPath: holding.path) }
        let reopened = ReplacedFiles(state: f.state)
        reopened.purge(at: start.addingTimeInterval(31 * day))
        if takesDiskAway {
            #expect(f.kept.isEmpty)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: holding.path)
            reopened.purge(at: start.addingTimeInterval(32 * day))
        }
        #expect(f.kept == ["Late user save"])
        #expect(files.fileExists(atPath: held.path))
        reopened.purge(at: start.addingTimeInterval(61 * day))
        #expect(f.kept == ["Late user save"])
        #expect(files.fileExists(atPath: held.path))
        reopened.purge(at: start.addingTimeInterval(63 * day))
        #expect(f.kept.isEmpty)
        #expect(!files.fileExists(atPath: holding.path))
    }

    @Test(arguments: [false, true])
    func aDisplacedSaveSurvivesAnotherWriteThroughTheEditorsHandle(removing: Bool) throws {
        let fixture = try F(), note = F.transcript()
        try fixture.sync([note])
        let editor = try FileHandle(forWritingTo: fixture.vault.appendingPathComponent(note.path))
        defer { try? editor.close() }
        let next = F.transcript(text: "[10:15:02] Priya: A new transcript")
        try fixture.sync(removing ? [] : [next], isPrivate: removing) { moment, _ in
            if moment == .checked { try F.save("First save", through: editor) }
            if moment == .exchanged { try fixture.write("Second save", to: note.path) }
        }
        #expect(fixture.read(note.path) == "Second save")
        try F.save("Third save", through: editor)
        ReplacedFiles(state: fixture.state).purge(at: .now)
        #expect(fixture.kept.contains("First save"))
        #expect(fixture.kept.contains("Third save"))
    }

    @Test func aSaveBetweenReadingAndMovingSurvivesAnotherWriteInTheStore() throws {
        let fixture = try F()
        try fixture.write("First save")
        let file = fixture.vault.appendingPathComponent(F.path)
        let editor = try FileHandle(forWritingTo: file)
        defer { try? editor.close() }
        let store = ReplacedFiles(state: fixture.state)
        try store.keep(file, from: F.path, at: .now, beforeMove: {
            try F.save("Second save", through: editor)
        })
        try F.save("Third save", through: editor)
        store.purge(at: .now)
        #expect(Set(fixture.kept) == ["First save", "Second save", "Third save"])
        store.purge(at: .now.addingTimeInterval(29 * 86_400))
        #expect(Set(fixture.kept) == ["First save", "Second save", "Third save"])
        store.purge(at: .now.addingTimeInterval(31 * 86_400))
        #expect(fixture.kept.isEmpty)
    }

    /// The date of a save during the move counts then, so the first cleanup doesn't take it for a later one.
    @Test func `the same text saved during the move is kept for 30 days`() throws {
        let fixture = try F(), store = ReplacedFiles(state: fixture.state), start = Date(), day: TimeInterval = 86_400
        try fixture.write("First save")
        let file = fixture.vault.appendingPathComponent(F.path)
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(-day)], ofItemAtPath: file.path)
        let editor = try FileHandle(forWritingTo: file)
        defer { try? editor.close() }
        try store.keep(file, from: F.path, at: start, afterMove: { try F.save("First save", through: editor) })
        store.purge(at: start.addingTimeInterval(29 * day))
        #expect(fixture.kept == ["First save"])
        store.purge(at: start.addingTimeInterval(31 * day))
        #expect(fixture.kept.isEmpty)
    }

    /// On another disk the editor's file stays the same one when an older copy of the library comes back.
    @Test func `an editor's saves survive a restored library that lacks them`() throws {
        let fixture = try F(), start = Date(), day: TimeInterval = 86_400
        let holding = fixture.home.appendingPathComponent("Other disk")
        let store = ReplacedFiles(state: fixture.state) { _, _ in
            try FileManager.default.createDirectory(at: holding, withIntermediateDirectories: false)
            return holding
        }
        try fixture.write("First save")
        let file = fixture.vault.appendingPathComponent(F.path)
        let editor = try FileHandle(forWritingTo: file)
        defer { try? editor.close() }
        try store.keep(file, from: F.path, at: start)
        try F.save("Second save", through: editor)
        store.purge(at: start.addingTimeInterval(day))

        let library = fixture.home.appendingPathComponent("Restored")
        try FileManager.default.copyItem(at: fixture.state, to: library)
        let restored = ReplacedFiles(state: library)
        let lost = try #require(F.files(restored.folder).first { $0.value == "Second save" })
        try FileManager.default.removeItem(at: restored.folder.appendingPathComponent(lost.key))
        try FileManager.default.removeItem(at: fixture.state)
        restored.purge(at: start.addingTimeInterval(2 * day))
        try F.save("Third save", through: editor)
        for age in [3.0, 4, 29] {
            restored.purge(at: start.addingTimeInterval(age * day))
            #expect(F.files(restored.folder).values.sorted() == ["First save", "Second save", "Third save"])
        }
        // The recreated version keeps the day OpenBean first saw it.
        restored.purge(at: start.addingTimeInterval(32 * day))
        #expect(Array(F.files(restored.folder).values) == ["Third save"])
        restored.purge(at: start.addingTimeInterval(34 * day))
        #expect(F.files(restored.folder).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: holding.appendingPathComponent("note.md").path))
    }
}
