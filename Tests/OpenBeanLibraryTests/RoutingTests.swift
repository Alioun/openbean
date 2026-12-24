// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
import XCTest

/// The Standard preset, row by row as `plan/note-sync/spec.md` lists it
final class RoutingTests: XCTestCase {
    private func goes(_ part: ConversationPart, _ label: ConversationLabel?, overheard: Bool = false) -> Set<SyncDestination> {
        Set(SyncDestination.allCases.filter { Routing.standard(part, to: $0, label: label, overheard: overheard) })
    }

    private let notes: Set<SyncDestination> = [.obsidian, .markdown, .mirror]
    private let open: [ConversationLabel?] = [nil, .personal, .work]

    func testTranscript() {
        for l in open { XCTAssertEqual(goes(.transcript, l), notes) }
        XCTAssertEqual(goes(.transcript, .private), [])
    }

    func testTodos() {
        for l in open { XCTAssertEqual(goes(.todos, l), Set(SyncDestination.allCases)) }
        XCTAssertEqual(goes(.todos, .private), [.obsidian, .markdown, .reminders, .mirror])
    }

    func testPartsThatGoToNotesForEveryLabel() {
        for part in [ConversationPart.summary, .keyPoints, .people, .place, .diaryLine] {
            for l in open + [.private] { XCTAssertEqual(goes(part, l), notes, "\(part) \(String(describing: l))") }
        }
    }

    func testRollupLines() {
        for l in open + [.private] { XCTAssertEqual(goes(.rollupLines, l), [.obsidian, .markdown]) }
    }

    func testOverheardConversationKeepsItsNoteAndDiaryLineOnly() {
        for l in open + [.private] {
            for part in ConversationPart.allCases {
                let dropped = [ConversationPart.todos, .people, .rollupLines].contains(part)
                XCTAssertEqual(goes(part, l, overheard: true), dropped ? [] : goes(part, l), "\(part) \(String(describing: l))")
            }
        }
    }
}
