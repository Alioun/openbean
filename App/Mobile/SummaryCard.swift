// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
import OpenBeanVoice
import SwiftUI

/// 摘要卡片：标题、摘要、要点、待办（可勾选）。没有摘要时可以手动生成；排队中、生成中、失败各有说法，待办另列一节
struct SummaryCard: View {
    let library: LibraryStore
    let recording: Recording

    private var notes: NoteService { library.notes }
    private var id: UInt32 { recording.id }

    var body: some View {
        let summary = notes.summary(id)
        let todos = notes.listedTodos(ofRecording: id)
        // The label control says why there is no summary, and holds the button that asks for one
        if summary != nil || notes.summarizing[id] != nil || notes.errors[id] != nil || !notes.waitsForPermission(id) {
            Section {
                if let s = summary {
                    VStack(alignment: .leading, spacing: 8) {
                        if !s.title.isEmpty { Text(s.title).font(.headline) }
                        Text(s.summary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                    if !s.keyPoints.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Key points").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(s.keyPoints, id: \.self) { p in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(verbatim: "•").foregroundStyle(.secondary)
                                    Text(p).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    PausedTodosNote(todos: todos)
                    ForEach(todos) { TodoRow(todo: $0, notes: notes) }
                }
                state(summary)
            } header: {
                HStack {
                    Text("Summary")
                    Spacer()
                    if summary != nil, !todos.isEmpty, let done = todos.doneCount {
                        Text(done == todos.count ? String(localized: "All done") : String(localized: "\(todos.count - done) to do"))
                    }
                }
            }
        }
        if summary == nil { TodoSections(todos: todos, library: library) }
    }

    @ViewBuilder
    private func state(_ summary: RecordingSummary?) -> some View {
        if let p = notes.summarizing[id] {
            if p <= 0 {
                // summarize() 先记 0；排到了、连上大模型服务后才往上走（前面可能还有别的摘要、日记在跑）
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Queued")
                        Text("Starts after any summaries or diary updates ahead of it, once the LLM service answers.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "clock")
                }
            } else {
                ProgressView(value: p) {
                    Label("Writing the summary…", systemImage: "sparkles")
                }
            }
        } else {
            let error = notes.errors[id]
            if let error {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text(error.message).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    if error.conversation == nil { Button("Try again") { notes.summarize(id) } }
                }
            }
            // One conversation's error doesn't take the place of the recording's own button
            if summary == nil, error == nil || error?.conversation != nil, !notes.waitsForPermission(id) { missingSummary }
        }
    }

    @ViewBuilder private var missingSummary: some View {
        if notes.canSummarize(recording) {
            VStack(alignment: .leading, spacing: 8) {
                Text("No summary yet. Summaries use the LLM service set in Settings; the transcript is sent to it.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Generate summary", systemImage: "sparkles") { notes.summarize(id) }
            }
        } else if recording.transcribed {
            Text("Nothing to summarise: no speech was found.").foregroundStyle(.secondary)
        } else {
            Text("A summary can be written once the recording is transcribed.").foregroundStyle(.secondary)
        }
    }
}

/// 一条能勾选的待办（摘要卡片、心力模式的一天、对话段共用）。没有记录的不能勾，前面是一个圆点
struct TodoRow: View {
    let todo: ListedTodo
    let notes: NoteService

    var body: some View {
        let done = todo.isDone
        let text = Text(todo.line).strikethrough(done).foregroundStyle(done ? .secondary : .primary)
            .fixedSize(horizontal: false, vertical: true)
        if let record = todo.record {
            Button { notes.setDone(record.id, !done) } label: {
                Label { text } icon: {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(done ? Color.accentColor : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(done ? Text("Done") : Text("Not done"))
            .accessibilityHint("Double-tap to toggle")
        } else {
            Label { text } icon: { PausedTodoDot() }
                .accessibilityElement(children: .combine)
        }
    }
}

/// 几条待办。「认出我的声音」标出了佩戴者自己的待办时分两节：我的在前，别人的在后（没有就不显示这一节）
struct TodoSections: View {
    let todos: [ListedTodo]
    let library: LibraryStore

    var body: some View {
        let mine = library.speakers.showsMarks ? todos.filter { $0.mine == true } : []
        if mine.isEmpty {
            section("To-dos", todos, note: true)
        } else {
            section("My to-dos", mine, note: true)
            section("Other people's to-dos", todos.filter { $0.mine != true })
        }
    }

    /// note：第一节，不能勾的原因只在这里说一次
    @ViewBuilder private func section(_ title: LocalizedStringKey, _ items: [ListedTodo], note: Bool = false) -> some View {
        if !items.isEmpty {
            Section {
                if note { PausedTodosNote(todos: todos) }
                ForEach(items) { TodoRow(todo: $0, notes: library.notes) }
            } header: {
                HStack {
                    Text(title)
                    Spacer()
                    if let done = items.doneCount { Text("\(done) of \(items.count) done").textCase(nil).monospacedDigit() }
                }
            }
        }
    }
}
