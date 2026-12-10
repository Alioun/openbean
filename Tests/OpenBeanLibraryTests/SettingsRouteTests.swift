// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
import XCTest

final class SettingsRouteTests: XCTestCase {
    /// 0.5 以前设置窗口的每个分页名都还能打开（换到设置页里对应的一类、一组）
    func testOldSettingsTabsStillResolve() {
        XCTAssertEqual(SettingsRoute(link: "heart"), SettingsRoute(.heart))
        XCTAssertEqual(SettingsRoute(link: "voice"), SettingsRoute(.voiceTyping))
        XCTAssertEqual(SettingsRoute(link: "polish"), SettingsRoute(.cleanUp))
        XCTAssertEqual(SettingsRoute(link: "library"), SettingsRoute(.library))
        XCTAssertEqual(SettingsRoute(link: "agent"), SettingsRoute(.agents))
        XCTAssertEqual(SettingsRoute(link: "about"), SettingsRoute(.about))
        XCTAssertEqual(SettingsRoute(link: "models"), SettingsRoute(.about), "0.4 以前的 models 页")
    }

    func testEveryLinkLandsInItsCategory() {
        let expected: [String: SettingsCategory] = [
            "": .general, "general": .general, "library": .general, "notes": .general,
            "about": .general, "models": .general, "updates": .general,
            "recorder": .recorder, "sync": .recorder,
            "heart": .heart,
            "voice": .voiceTyping, "dictation": .voiceTyping, "voice-typing": .voiceTyping,
            "polish": .voiceTyping, "clean-up": .voiceTyping, "cleanup": .voiceTyping,
            "ai": .ai, "llm": .ai, "summaries": .ai, "agent": .ai, "agents": .ai, "mcp": .ai,
        ]
        for (link, category) in expected {
            XCTAssertEqual(SettingsRoute(link: link)?.category, category, link)
        }
    }

    func testNewNamesAndDefaults() {
        XCTAssertEqual(SettingsRoute(link: ""), SettingsRoute(.general))
        XCTAssertNil(SettingsRoute(link: "")?.anchor)
        XCTAssertEqual(SettingsRoute(link: "Voice"), SettingsRoute(.voiceTyping))
        XCTAssertEqual(SettingsRoute(link: "cleanup")?.anchor, .cleanUp)
        XCTAssertEqual(SettingsRoute(link: "llm")?.anchor, .llmServer)
        XCTAssertEqual(SettingsRoute(link: "summaries")?.anchor, .summaries)
        XCTAssertNil(SettingsRoute(link: "nonsense"))
    }

    /// 一组只属于一类：按组建的位置，类别跟着组走
    func testAnchorDecidesCategory() {
        for anchor in SettingsAnchor.allCases {
            XCTAssertEqual(SettingsRoute(anchor).category, anchor.category)
            XCTAssertEqual(SettingsRoute(anchor).anchor, anchor)
        }
    }
}
