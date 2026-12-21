// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
import SwiftUI

/// 主窗口开着时菜单栏里的菜单：「前往」换页面和换天，「显示」收起侧栏和录音列表，⌘, 去设置页
struct MainCommands: Commands {
    let model: AppModel

    /// 录音页的列表收起了没有（录音页的工具栏按钮也用这个键）
    static let listHiddenKey = "libraryListHidden"

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { model.nav.section = .settings }
                .keyboardShortcut(",", modifiers: .command)
        }
        SidebarCommands()
        CommandGroup(after: .sidebar) { ListToggleItem(nav: model.nav) }
        CommandMenu("Go") { GoMenuItems(model: model) }
        CommandGroup(before: .windowList) { CloudQueueMenuItem() }
    }
}

private struct CloudQueueMenuItem: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Cloud transcription queue") {
            openWindow(id: CloudQueueView.windowID)
            bringToFront(CloudQueueView.windowID)
        }
        Divider()
    }
}

// 菜单项放在 View 里：View 的 body 会跟着 @Observable 的 nav 重算，菜单项的可用状态才会随页面和日子更新

private struct ListToggleItem: View {
    let nav: Navigator
    @AppStorage(MainCommands.listHiddenKey) private var listHidden = false

    var body: some View {
        Button(listHidden ? "Show list" : "Hide list") { withAnimation { listHidden.toggle() } }
            .keyboardShortcut("l", modifiers: [.command, .option])
            .disabled(nav.section != .library)
    }
}

private struct GoMenuItems: View {
    let model: AppModel

    private var nav: Navigator { model.nav }
    private var boundary: DayBoundary { DayBoundary(startHour: model.settings.dayStartHour) }
    /// 「前一天」「后一天」「今天」只在看心力模式的日子时有用；别的页面上 ⌘← ⌘→ 留给文字框
    private var onDays: Bool { nav.section == .heart && model.settings.heartMode }

    var body: some View {
        ForEach(Array(MainSection.pages.enumerated()), id: \.offset) { i, s in
            Button(s.title) { nav.section = s }
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
        }
        Divider()
        Button("Previous day") { nav.showDay(offsetBy: -1, boundary: boundary) }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(!onDays)
        Button("Next day") { nav.showDay(offsetBy: 1, boundary: boundary) }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(!onDays || nav.day == nil)
        Button("Today") { nav.day = nil }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(!onDays || nav.day == nil)
    }
}
