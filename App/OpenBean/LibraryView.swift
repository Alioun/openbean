// SPDX-License-Identifier: Apache-2.0

import AVFoundation
import OpenBeanKit
import OpenBeanVoice
import Observation
import OpenBeanLibrary
import SwiftUI

// MARK: - 录音列表：按日期分组（录音库页的中间一栏）

struct RecordingList: View {
    @Bindable var library: LibraryStore
    let nav: Navigator
    @Binding var selection: UInt32?
    @Binding var query: String
    @State private var confirmDelete: Recording?
    @State private var confirmDeleteLocal: Recording?
    @State private var cloudRequest: CloudRequest?
    @State private var replaceLocally: Recording?
    @State private var deleteError: String?
    @State private var localDeleteFailed = false
    /// ⌘-click and ⇧-click select several. One selected recording is the window's `selection`.
    @State private var selected: Set<UInt32> = []

    private var items: [Recording] { library.visible.filter { library.matches($0, query: query) } }

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: $selected) {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.items) { r in
                            RecordingRow(recording: r, snippet: library.snippet(r.id), transcribing: library.transcriptionProgress(r.id),
                                         transfer: library.transfers.transfer(r.id), waiting: library.transfers.waiting.contains(r.id))
                                .tag(r.id)
                                .id(r.id)
                                // 从概览点进来的那条亮一下再退回选中色
                                .background(RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.accentColor.opacity(nav.flash == r.id ? 0.45 : 0))
                                    .padding(.horizontal, -6).padding(.vertical, -3))
                        }
                    }
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: UInt32.self) { ids in
                let chosen = items.filter { ids.contains($0.id) }
                if chosen.count == 1, let r = chosen.first {
                    RecordingMenu(recording: r, library: library,
                                  transcribeInCloud: { cloudRequest = CloudRequest([r]) },
                                  replaceLocally: { replaceLocally = r },
                                  deleteLocal: { confirmDeleteLocal = r },
                                  deleteFromRecorder: { confirmDelete = r })
                } else if chosen.count > 1 {
                    Button("Transcribe \(chosen.count) recordings in the cloud…") { cloudRequest = CloudRequest(chosen) }
                        .disabled(!chosen.contains(where: library.canRequestCloudTranscript))
                }
            }
            .onChange(of: nav.flash) { _, id in
                guard let id else { return }
                query = ""
                selected = [id]
                proxy.scrollTo(id, anchor: .center)
            }
            .onAppear {
                if let id = selection {
                    selected = [id]
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
        .onChange(of: selected) { _, now in
            library.multiSelection = now.count > 1 ? now : []
            if now.isEmpty { selection = nil }
            if now.count == 1, let id = now.first, id != selection { selection = id }
        }
        .onChange(of: selection) { _, id in
            if let id, !selected.contains(id) { selected = [id] }
        }
        .onChange(of: items.map(\.id)) { _, visible in
            selected.formIntersection(visible)
        }
        .onChange(of: library.filter) { selected = selection.map { [$0] } ?? [] }
        .onDisappear { library.multiSelection = [] }
        .sheet(item: $cloudRequest) { CloudTranscriptionSheet(request: $0, library: library) }
        .modifier(ConfirmLocalTranscription(recording: $replaceLocally, library: library))
        .confirmationDialog("Delete this recording from the recorder?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            presenting: confirmDelete) { r in
            Button("Delete from recorder", role: .destructive) {
                Task { deleteError = await library.deleteFromRecorder([r.id]) }
            }
        } message: { _ in
            Text("This cannot be undone. The copy on this Mac is kept.")
        }
        // 云端队列里的预览和已完成的部分也会删除。
        .confirmationDialog(confirmDeleteLocal.map { String(localized: "Delete \($0.displayTitle) from this Mac?") } ?? "",
                            isPresented: Binding(get: { confirmDeleteLocal != nil }, set: { if !$0 { confirmDeleteLocal = nil } }),
                            presenting: confirmDeleteLocal) { r in
            Button("Delete from Mac", role: .destructive) { localDeleteFailed = !library.deleteLocal(r.id) }
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: { r in
            Text("This deletes the audio, transcript, summary and any cloud previews or saved sections on this Mac.")
            if library.notes.vault.mayHaveNotes { Text("If OpenBean wrote notes about this recording, they stay in your notes folder.") }
            if !r.onDevice { Text("The recording is no longer on the recorder. This can't be undone.") }
        }
        .alert("Couldn't delete the local copy", isPresented: $localDeleteFailed) {
            Button("OK") {}
        } message: {
            Text("Check disk space and file permissions, then try deleting again.")
        }
        .alert("Couldn't delete from the recorder", isPresented: Binding(
            get: { deleteError != nil }, set: { if !$0 { deleteError = nil } }
        )) {
            Button("OK") { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
        .overlay {
            if items.isEmpty {
                if !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ContentUnavailableView {
                        Label(emptyTitle, systemImage: library.filter.icon)
                    } description: {
                        Text(emptyDetail)
                    }
                }
            }
        }
        // 页脚：这一组录音一共多长（原来概览里的「录音时长」）
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !items.isEmpty {
                VStack(spacing: 0) {
                    Divider()
                    VStack(spacing: 5) {
                        Text(footer).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        // Every eligible untranscribed recording in one confirmation. Never sent without it.
                        let eligible = library.filter == .untranscribed ? items.filter(library.canRequestCloudTranscript) : []
                        if !eligible.isEmpty {
                            Button("Transcribe all in the cloud…") { cloudRequest = CloudRequest(eligible) }
                                .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .background(.bar)
            }
        }
    }

    private var footer: String {
        let secs = items.reduce(0) { $0 + $1.duration }
        let units: Set<Duration.UnitsFormatStyle.Unit> = secs >= 3600 ? [.hours, .minutes] : [.minutes]
        let total = Duration.seconds(secs).formatted(.units(allowed: units, width: .abbreviated))
        return String(localized: "\(items.count) recordings · \(total)")
    }

    private var emptyTitle: LocalizedStringKey {
        switch library.filter {
        case .all: return "No recordings"
        case .onRecorder: return "Everything is synced"
        case .untranscribed: return "Everything is transcribed"
        case .todos: return "No to-dos"
        }
    }

    private var emptyDetail: LocalizedStringKey {
        switch library.filter {
        case .all: return "Sync downloads recordings from your recorder."
        case .onRecorder: return "No recordings are waiting on the recorder."
        case .untranscribed: return "Every recording on this Mac has a transcript."
        case .todos: return "Summaries with to-dos show up here."
        }
    }

    /// 今天 / 昨天 / 本周 / 按月。和「今天」页同一个分天函数（一天从凌晨 4 点算）：凌晨 1 点的录音算前一天
    private var sections: [(title: String, items: [Recording])] {
        let cal = Calendar.current
        let b = library.dayBoundary
        let today = b.day(of: Date()), yesterday = b.day(today, offsetBy: -1)
        var order: [String] = []
        var groups: [String: [Recording]] = [:]
        for r in items {
            let day = b.day(of: r.start)
            let key: String
            if day == today { key = String(localized: "Today") }
            else if day == yesterday { key = String(localized: "Yesterday") }
            else if cal.isDate(day, equalTo: today, toGranularity: .weekOfYear) { key = String(localized: "This week") }
            else { key = day.formatted(.dateTime.year().month(.wide)) }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(r)
        }
        return order.map { ($0, groups[$0]!) }
    }
}

/// 没有标题的录音怎么称呼（列表、概览共用）：今天只写时间；昨天写「昨天」加时间（列表里组标题已经写了就只写时间）；
/// 一周内写星期几加时间；今年写月日加时间；更早的才带年份
enum RelativeDate {
    static func name(_ d: Date, grouped: Bool = false, now: Date = Date()) -> String {
        let cal = Calendar.current
        let time = d.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(d) { return time }
        if cal.isDateInYesterday(d) { return grouped ? time : String(localized: "Yesterday \(time)") }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 99
        if days < 7 { return d.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
        if cal.isDate(d, equalTo: now, toGranularity: .year) { return d.formatted(.dateTime.month().day().hour().minute()) }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

/// 一条录音传输进度的说法（列表行和详情页共用，蓝牙和 Wi‑Fi 一样）
enum TransferText {
    static func percent(_ t: RecordingTransfer) -> String {
        let fraction = Double(t.wholePercent) / 100
        return fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    static func waiting(_ transfer: RecordingTransfer?) -> String {
        guard let transfer else { return String(localized: "Waiting to download") }
        if transfer.fraction == 1 { return String(localized: "Waiting · Checking the download") }
        return String(localized: "Waiting · \(percent(transfer)) saved")
    }

    /// 列表行的第二行：「43% · 约剩 12 分钟」「暂停 · 43%」
    static func row(_ t: RecordingTransfer) -> String {
        let p = percent(t)
        switch t.phase {
        case let .receiving(left?): return String(localized: "\(p) · \(SyncStatus.phrase(left)) left")
        case .receiving: return String(localized: "Downloading · \(p)")
        case .pausedForVoiceTyping: return String(localized: "Paused · \(p)")
        case .interrupted where t.fraction == 1: return String(localized: "Download unconfirmed")
        case .interrupted: return String(localized: "Interrupted · \(p)")
        }
    }

    /// 详情页的小标题
    static func title(_ t: RecordingTransfer) -> String {
        switch t.phase {
        case .receiving: return t.route == .wifi ? String(localized: "Downloading over Wi‑Fi") : String(localized: "Downloading over Bluetooth")
        case .pausedForVoiceTyping: return String(localized: "Download paused")
        case .interrupted: return String(localized: "Download interrupted")
        }
    }

    /// 详情页进度条下面那行。`resumes`：会不会自己接着下；`recorderGone`：录音豆还没连回来
    static func detail(_ t: RecordingTransfer, resumes: Bool, recorderGone: Bool) -> String {
        let p = percent(t)
        switch t.phase {
        case .receiving(nil): return p
        case .receiving: return row(t)
        case .pausedForVoiceTyping: return String(localized: "\(p) saved · Continues after voice typing")
        case .interrupted where t.fraction == 1:
            guard resumes else { return row(t) }
            return recorderGone ? String(localized: "Download unconfirmed · Continues when the recorder reconnects")
                                : String(localized: "Download unconfirmed · Continues automatically")
        case .interrupted:
            guard resumes else { return String(localized: "\(p) saved") }
            return recorderGone ? String(localized: "\(p) saved · Continues when the recorder reconnects")
                                : String(localized: "\(p) saved · Continues automatically")
        }
    }

    static func icon(_ t: RecordingTransfer) -> String {
        switch t.phase {
        case .receiving: return "arrow.down.circle"
        case .pausedForVoiceTyping: return "pause.circle"
        case .interrupted: return "arrow.clockwise.circle"
        }
    }
}

struct RecordingRow: View {
    let recording: Recording
    let snippet: String?
    let transcribing: Double?
    /// 正在下载或停在半路时的进度
    var transfer: RecordingTransfer? = nil
    var waiting = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(snippet == nil ? 1 : 2)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                Text(LibraryStore.clock(recording.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                status
            }
        }
        .padding(.vertical, 3)
    }

    private var title: String {
        if let t = recording.title, !t.isEmpty { return t }
        // 列表按今天 / 昨天 / 本周 / 月分了组，组标题已经说了是哪天
        return RelativeDate.name(recording.start, grouped: true)
    }

    private var subtitle: String {
        if let snippet { return snippet }
        if transcribing != nil { return String(localized: "Transcribing…") }
        if waiting { return TransferText.waiting(transfer) }
        if let transfer { return TransferText.row(transfer) }
        if !recording.downloaded { return String(localized: "On your recorder") }
        if !recording.transcribed { return String(localized: "Not transcribed") }
        return String(localized: "No speech")
    }

    @ViewBuilder private var status: some View {
        if let p = transcribing {
            ProgressView(value: p).progressViewStyle(.circular).controlSize(.mini)
        } else if waiting {
            Image(systemName: "clock").foregroundStyle(.secondary).help(TransferText.waiting(transfer))
        } else if let transfer {
            if case .receiving = transfer.phase {
                ProgressView(value: transfer.fraction).progressViewStyle(.circular).controlSize(.mini)
                    .accessibilityLabel(Text("Download progress"))
            } else {
                Image(systemName: TransferText.icon(transfer)).foregroundStyle(.secondary).help(TransferText.title(transfer))
            }
        } else if !recording.downloaded {
            Image(systemName: "arrow.down.circle").foregroundStyle(.secondary).help("On your recorder")
        } else if recording.isDictation {
            Image(systemName: "keyboard").foregroundStyle(.secondary).help("Voice typing clip")
        }
    }
}

struct RecordingMenu: View {
    let recording: Recording
    let library: LibraryStore
    let transcribeInCloud: () -> Void
    let replaceLocally: () -> Void
    /// 「删除本机副本…」：由列表弹确认框
    let deleteLocal: () -> Void
    /// 「从录音豆删除…」：由列表弹确认框
    let deleteFromRecorder: () -> Void
    var body: some View {
        if recording.onDevice && !recording.downloaded && !library.syncRunning && !library.wifiRunning {
            Button("Download") { Task { await library.syncAll(ids: [recording.id]) } }
        }
        if recording.downloaded {
            CloudTranscriptionButton(recording: recording, library: library, action: transcribeInCloud)
            LocalTranscriptionButton(recording: recording, library: library, replace: replaceLocally)
            if library.notes.canSummarize(recording) {
                Button(library.notes.summary(recording.id) != nil ? "Summarise again" : "Summarise") { library.notes.summarize(recording.id) }
                    .disabled(library.notes.summarizing[recording.id] != nil)
            }
            Button("Show in Finder") { library.showInFinder(recording) }
            Divider()
            Button("Delete local copy…", role: .destructive, action: deleteLocal)
        }
        if library.mayDeleteFromRecorder(recording) {
            Button("Delete from recorder…", role: .destructive, action: deleteFromRecorder)
                .disabled(!library.recorderIdle)
        }
    }
}

private struct LocalTranscriptionButton: View {
    let recording: Recording
    let library: LibraryStore
    let replace: () -> Void

    var body: some View {
        Button(recording.transcribed ? "Transcribe again on this Mac…" : "Transcribe on this Mac") {
            if recording.transcribed { replace() }
            else { Task { await library.transcribe(recording.id) } }
        }
        .disabled(recording.audioRemoved || library.transcriptionProgress(recording.id) != nil)
    }
}

private struct ConfirmLocalTranscription: ViewModifier {
    @Binding var recording: Recording?
    let library: LibraryStore

    func body(content: Content) -> some View {
        content.confirmationDialog("Replace the transcript with a local transcription?",
                                   isPresented: Binding(get: { recording != nil }, set: { if !$0 { recording = nil } }),
                                   presenting: recording) { item in
            Button("Replace transcript", role: .destructive) { Task { await library.transcribe(item.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("This replaces the text for \(item.displayTitle) and removes any Astra speaker labels and tone cues.")
        }
    }
}

private struct CloudTranscriptionButton: View {
    let recording: Recording
    let library: LibraryStore
    let action: () -> Void

    var body: some View {
        if !recording.isDictation {
            Button("Transcribe in the cloud…", action: action)
                .disabled(!library.canRequestCloudTranscript(for: recording))
        }
    }
}

// MARK: - 详情

struct RecordingDetail: View {
    let recording: Recording
    let library: LibraryStore
    let device: DeviceController
    @State private var title = ""
    @State private var player = PlayerModel()
    @State private var confirmWifi = false
    @State private var cloudRequest: CloudRequest?
    @State private var replaceLocally: Recording?
    @State private var saveNote = false
    @State private var editingTitle = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        Group {
            if recording.downloaded {
                document
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    Divider()
                    if library.transfers.waiting.contains(recording.id) {
                        Label(TransferText.waiting(library.transfers.transfer(recording.id)), systemImage: "clock").font(.headline)
                    } else if let t = library.transfers.transfer(recording.id) {
                        transferProgress(t)
                    } else {
                        notDownloaded
                    }
                    Spacer()
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 32).padding(.top, 20)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .toolbar { toolbar }
        .sheet(item: $cloudRequest) { CloudTranscriptionSheet(request: $0, library: library) }
        .modifier(ConfirmLocalTranscription(recording: $replaceLocally, library: library))
        .onAppear {
            title = recording.title ?? ""
            if recording.downloaded { player.load(library.audioURL(recording.id)) }
            #if DEMO || DEBUG
            if Flavor.isFake {
                player.demoDuration(recording.duration) // 演示版、预览没有音频，时长按录音算
                if let t = DemoState.shared.playAt { player.demoPlaying(at: t) } // 看「正在播放」的高亮
            }
            #endif
        }
        .task(id: recording.downloaded) { await library.loadPeaks(recording.id) }
        .onChange(of: recording.downloaded) { _, now in if now { player.load(library.audioURL(recording.id)) } }
        .onDisappear { player.stop() }
        // 摘要可能给录音起了标题：没在编辑时跟着更新，免得把它改回空
        .onChange(of: recording.title) { _, t in if !editingTitle { title = t ?? "" } }
        .modifier(SaveNoteModifier(recording: recording, notes: library.notes, request: $saveNote))
        .confirmationDialog("Download over Wi‑Fi?", isPresented: $confirmWifi) {
            Button("Download over Wi‑Fi") { Task { await library.syncViaWifi(ids: [recording.id]) } }
        } message: {
            Text("About 100× faster than Bluetooth. Your Mac joins the recorder's own Wi‑Fi and is offline for about a minute, then reconnects to your usual network.")
        }
    }

    /// 按文档排：标题、摘要导语、待办、要点、全文（按停顿并成段落；有多段对话时按段分节）；播放条浮在底部
    private var document: some View {
        let segs = library.transcript(recording.id)
        // 每句显示的文字（干净版或原文，跟着设置）；下标和 segs 一一对应
        let shown = library.readingLines(recording.id)
        let conversations = library.conversations.conversations(recording.id)
        let sections = TranscriptSections(segs, conversations: conversations)
        let paras = sections.paragraphs
        // 重点标记归到句子上（先敲后说：落在两句之间的归后一句）
        let marks = MarkPlacement.byLine(library.marks(recording.id), spans: segs.map { ($0.start, $0.end) })
        let current = player.playing ? segs.firstIndex { player.time >= $0.start && player.time < $0.end + 0.3 } : nil
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        header
                        // 有多段对话时，标签在各段的小标题下面
                        if conversations.count == 1, let only = conversations.first {
                            ConversationLabelControl(library: library, recording: recording.id, conversation: only)
                        }
                        if library.conversations.holdsPrivate(recording.id) {
                            NotesQuotingPrivate(library: library, recording: recording.id)
                        }
                    }
                    SummaryCard(recording: recording, notes: library.notes)
                    transcript(segs, shown: shown, sections: sections, marks: marks, current: current)
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 32).padding(.top, 20)
                .padding(.bottom, 96) // 给浮动播放条留位置
                .frame(maxWidth: .infinity)
            }
            .onChange(of: current) { _, i in
                guard let i, let p = paras.firstIndex(where: { $0.contains(i) }) else { return }
                withAnimation { proxy.scrollTo(p, anchor: .center) }
            }
        }
        // 点一句从那里播放：每句是一个 openbean-seek://<下标> 链接；标记记号是 openbean-mark://<百分之一秒>，从标记处播放
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "openbean-seek", let i = Int(url.host ?? ""), segs.indices.contains(i) {
                player.play(from: segs[i].start)
            } else if url.scheme == "openbean-mark", let c = Int(url.host ?? "") {
                player.play(from: Double(c) / 100)
            }
            return .handled
        })
        .overlay(alignment: .bottom) {
            Group {
                if recording.audioRemoved {
                    // 心力模式按设置删了本机音频：文字照常，播放条换成一句说明
                    Label("Audio deleted as set in Heart mode. The transcript is kept.", systemImage: "waveform.slash")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                } else {
                    PlayerStrip(player: player, peaks: library.peaks(recording.id))
                }
            }
                .padding(.leading, 8).padding(.trailing, 18).padding(.vertical, 8)
                // 玻璃染上窗口底色：转写文字从下面滚过时，波形和时间也看得清（系统设置里把玻璃调到最透时也一样）
                .glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.92)), in: .capsule)
                .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
                .frame(maxWidth: 680)
                .padding(.horizontal, 32).padding(.bottom, 16)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(meta).font(.callout).foregroundStyle(.secondary)
            if editingTitle {
                TextField("Title", text: $title, prompt: Text(recording.displayTitle))
                    .textFieldStyle(.plain)
                    .font(.system(size: 26, weight: .bold))
                    .focused($titleFocused)
                    .onSubmit { commitTitle() }
                    .onExitCommand { title = recording.title ?? ""; editingTitle = false }
                    .onChange(of: titleFocused) { _, f in if !f && editingTitle { commitTitle() } }
            } else {
                // 平时是文字：双击、回车或右键「重命名」才变成输入框
                Text(recording.displayTitle)
                    .font(.system(size: 26, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(count: 2) { startEditing() }
                    .contextMenu { Button("Rename") { startEditing() } }
                    .help("Double-click to rename")
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityAction(named: Text("Rename")) { startEditing() }
            }
        }
        .background {
            Button("Rename") { startEditing() }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(editingTitle)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }

    /// 「2026年11月13日 星期五 上午10:00 · 58:06 · 已转写」
    private var meta: String {
        // 没有自定义标题时，大标题已经是日期和时间，这里只补星期
        let when = recording.title?.isEmpty == false
            ? recording.start.formatted(date: .complete, time: .shortened)
            : recording.start.formatted(.dateTime.weekday(.wide))
        var parts = [when, LibraryStore.clock(recording.duration)]
        if library.transcriptionProgress(recording.id) != nil { parts.append(String(localized: "Transcribing…")) }
        else if !recording.downloaded {
            if library.transfers.transfer(recording.id) == nil, !library.transfers.waiting.contains(recording.id) {
                parts.append(String(localized: "On your recorder"))
            }
        }
        else if !recording.transcribed { parts.append(String(localized: "Not transcribed")) }
        return parts.joined(separator: " · ")
    }

    private func startEditing() {
        title = recording.title ?? ""
        editingTitle = true
        DispatchQueue.main.async { titleFocused = true }
    }

    private func commitTitle() {
        library.rename(recording.id, to: title)
        editingTitle = false
    }

    private var prefersAstra: Bool { library.settings.astraProvider != nil && !recording.isDictation }

    @ViewBuilder private var transcribeButton: some View {
        if prefersAstra {
            Button { cloudRequest = CloudRequest([recording]) } label: {
                Label("Transcribe with Astra…", systemImage: "icloud")
            }
            .disabled(!library.canRequestCloudTranscript(for: recording))
        } else {
            Button { Task { await library.transcribe(recording.id) } } label: {
                Label("Transcribe on this Mac", systemImage: "text.bubble")
            }
            .disabled(recording.audioRemoved || library.transcriptionProgress(recording.id) != nil)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // 一个带文字的主操作（还没做的那一步：转写或摘要），其余的在「更多」里
        ToolbarItem(placement: .primaryAction) {
            if recording.downloaded {
                if let p = library.transcriptionProgress(recording.id) {
                    ProgressView(value: p) { Text("Transcribing…") }.frame(width: 140)
                } else if !recording.transcribed {
                    transcribeButton.labelStyle(.titleAndIcon)
                } else if !recording.isDictation {
                    SummariseButton(recording: recording, notes: library.notes)
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            if recording.downloaded {
                Menu {
                    CloudTranscriptionButton(recording: recording, library: library) { cloudRequest = CloudRequest([recording]) }
                    if recording.transcribed || prefersAstra {
                        LocalTranscriptionButton(recording: recording, library: library) { replaceLocally = recording }
                    }
                    if library.notes.summary(recording.id) != nil {
                        Button("Summarise again") { library.notes.summarize(recording.id) }
                            .disabled(!library.notes.canSummarize(recording) || library.notes.summarizing[recording.id] != nil)
                    }
                    Divider()
                    Button("Copy transcript") {
                        NSPasteboard.general.clearContents()
                        // 跟着「去掉语气词」的设置
                        let lines = library.exportLines(recording.id).filter { !$0.isEmpty }
                        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                    }.disabled(!recording.transcribed)
                    Button("Export transcript as Markdown…") { library.exportMarkdown(recording.id) }.disabled(!recording.transcribed)
                    Button("Export audio (Ogg Opus)…") { library.exportAudio(recording.id) }.disabled(recording.audioRemoved)
                    if library.notes.vault.covers(recording.id) {
                        let files = library.notes.vault.files(of: recording.id)
                        Button("Show note in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) }.disabled(files.isEmpty)
                    } else {
                        Button("Save note to folder") { saveNote = true }.disabled(!library.notes.canSummarize(recording))
                    }
                    Divider()
                    Button("Show in Finder") { library.showInFinder(recording) }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .help("More")
            }
        }
    }

    @ViewBuilder private func transcript(_ segs: [TranscriptSegment], shown: [String], sections: TranscriptSections,
                                         marks: [Int: [Double]], current: Int?) -> some View {
        let paras = sections.paragraphs
        if segs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if library.cloud.owns(recording.id) {
                    CloudQueueNotice(recording: recording, library: library)
                } else if library.transcriptionProgress(recording.id) != nil {
                    Text("Transcribing…").foregroundStyle(.secondary)
                } else {
                    if let failure = library.astraFailures[recording.id] {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(recording.transcribed ? "No speech found." : "Not transcribed yet.").foregroundStyle(.secondary)
                    }
                    if !recording.transcribed {
                        HStack {
                            transcribeButton
                            if prefersAstra {
                                LocalTranscriptionButton(recording: recording, library: library) { replaceLocally = recording }
                            }
                        }
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Transcript").font(.headline)
                    Spacer()
                    TranscriptStylePicker(settings: library.settings)
                }
                CloudQueueNotice(recording: recording, library: library)
                if segs.contains(where: { $0.speakerLabel != nil || $0.sound != nil }) {
                    Text("GPT-6.3 Astra estimates who spoke and when. Brackets describe sounds and changes in tone.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(paras.indices, id: \.self) { p in
                        let r = paras[p]
                        let pMarks = marks.filter { r.contains($0.key) }
                        VStack(alignment: .leading, spacing: 14) {
                            // 一段对话的第一个段落前放这段的小标题（只有一段对话时没有）
                            if let c = sections.heading(before: p) {
                                VStack(alignment: .leading, spacing: 6) {
                                    ConversationHeading(conversation: c)
                                    ConversationLabelControl(library: library, recording: recording.id, conversation: c)
                                    LeftOutSummary(library: library, recording: recording.id, conversation: c)
                                }
                                .padding(.top, p == 0 ? 0 : 12)
                            }
                            // 干净版里整段都是语气词（又没有标记）时不显示这段
                            if !pMarks.isEmpty || r.contains(where: { !shown[$0].isEmpty || segs[$0].sound != nil }) {
                                TranscriptParagraph(segments: Array(segs[r]), texts: Array(shown[r]), first: r.lowerBound,
                                                    current: current.flatMap { r.contains($0) ? $0 : nil },
                                                    marks: pMarks,
                                                    wearer: library.speakers.showsMarks)
                                    .equatable()
                            }
                        }
                        .id(p)
                    }
                }
            }
        }
    }

    /// 正在下载或停在半路：进度条、百分比、剩余时间或怎么接着下，代替下载按钮和预计时长
    private func transferProgress(_ t: RecordingTransfer) -> some View {
        let detail = TransferText.detail(t, resumes: library.resumesOnItsOwn(recording.id), recorderGone: !device.isReady)
        return VStack(alignment: .leading, spacing: 8) {
            Label(TransferText.title(t), systemImage: TransferText.icon(t))
                .font(.headline)
            ProgressView(value: t.fraction)
                .frame(maxWidth: 360)
                .accessibilityLabel(Text("Download progress"))
                .accessibilityValue(Text(detail))
            Text(detail)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            // 停在半路、连接空着：不用等自动重试，从收过的地方接着下
            if case .interrupted = t.phase, device.isReady, device.activity == .idle, !library.syncRunning, !library.wifiRunning {
                Button("Resume download") { Task { await library.syncAll(ids: [recording.id]) } }
                    .padding(.top, 4)
                wifiDownload
            }
        }
    }

    @ViewBuilder private var wifiDownload: some View {
        if recording.duration > 600 {
            Button("Download over Wi‑Fi (faster)…") { confirmWifi = true }
                .disabled(!device.isReady || device.activity != .idle)
        }
    }

    private var notDownloaded: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("This recording is still on your recorder.",
                  systemImage: "arrow.down.circle")
                .font(.headline)
            HStack(spacing: 10) {
                Button("Download over Bluetooth") { Task { await library.syncAll(ids: [recording.id]) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!device.isReady || device.activity != .idle)
                // 和侧栏、概览的「蓝牙约需 N 分钟」同一套算法和说法
                Text("About \(SyncStatus.phrase(library.downloadSeconds(recording))) over Bluetooth").font(.caption).foregroundStyle(.secondary)
            }
            wifiDownload
        }
    }
}

/// 全文怎么分：只有一段对话（或还没切段）时就是按停顿并成的段落；有多段时先按对话段分节，节内再并段落，
/// 段落不跨节。段的句子范围和转写对不上时（转写刚变、段还没重算）当作没有段
struct TranscriptSections {
    let paragraphs: [Range<Int>]
    /// 段落下标 → 从这个段落开始的对话段
    private let starts: [Int: Conversation]

    init(_ segs: [TranscriptSegment], conversations: [Conversation]) {
        let valid = conversations.count > 1
            && conversations.first?.from == 0 && conversations.last?.to == segs.count
            && zip(conversations, conversations.dropFirst()).allSatisfy { $0.to == $1.from && $0.from < $0.to }
        guard valid else {
            paragraphs = TranscriptParagraphs.group(segs)
            starts = [:]
            return
        }
        var paras: [Range<Int>] = [], starts: [Int: Conversation] = [:]
        for c in conversations {
            starts[paras.count] = c
            paras += TranscriptParagraphs.group(Array(segs[c.lines])).map { ($0.lowerBound + c.from)..<($0.upperBound + c.from) }
        }
        paragraphs = paras
        self.starts = starts
    }

    func heading(before paragraph: Int) -> Conversation? { starts[paragraph] }
}

/// 全文里一段对话的小标题：段摘要的标题（还没有时只有时间）、起止时刻和时长
struct ConversationHeading: View {
    let conversation: Conversation

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let t = conversation.summary?.title, !t.isEmpty {
                Text(t).font(.title3.weight(.semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            } else {
                Text(conversation.clockRange).font(.title3.weight(.semibold).monospacedDigit())
                Text(LibraryStore.clock(conversation.duration)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var detail: String { "\(conversation.clockRange) · \(LibraryStore.clock(conversation.duration))" }
}

/// 转写的一段：左边是这段第一句的时间，右边是连在一起的句子。每句是一个链接，点了从那句播放；正在播的那句标亮
struct TranscriptParagraph: View, Equatable {
    let segments: [TranscriptSegment]
    /// 每句显示的文字（干净版或原文）；空的句子不显示（它的标记照样显示）
    let texts: [String]
    /// segments[0] 在整份转写里的下标
    let first: Int
    let current: Int?
    /// 重点标记：整份转写里的句子下标 → 落在这句的标记（秒）。这句前面放一个 ⚑，点了从标记处播放
    var marks: [Int: [Double]] = [:]
    /// 「认出我的声音」开着：佩戴者说的句子前面放一个小圆点（WearerMark）
    var wearer = false

    static func == (a: Self, b: Self) -> Bool {
        a.first == b.first && a.current == b.current && a.segments == b.segments && a.texts == b.texts && a.marks == b.marks
            && a.wearer == b.wearer
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(LibraryStore.clock(segments.first?.start ?? 0))
                .font(.caption.monospacedDigit())
                .frame(width: 46, alignment: .trailing)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if let title = segments.first?.speakerTitle {
                    Text(title).font(.callout.weight(.semibold))
                }
                Text(attributed)
                    .font(.system(size: 15))
                    .lineSpacing(5)
                    .tint(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help(marks.isEmpty ? Text("Click a sentence to play from there")
              : Text("Click a sentence to play from there. ⚑ is a moment you marked on the recorder; click it to play from the mark."))
    }

    private var attributed: AttributedString {
        var out = AttributedString()
        var previous: String?
        for (k, seg) in segments.enumerated() {
            let words = k < texts.count ? texts[k] : seg.text
            let text = seg.annotatedText(words)
            let flags = marks[first + k] ?? []
            // 干净版里空了的句子不显示（落在它上面的标记照样显示）
            if text.isEmpty && flags.isEmpty { continue }
            if let p = previous, !text.isEmpty { out += AttributedString(TranscriptParagraphs.joiner(after: p, before: text)) }
            for m in flags {
                var flag = AttributedString("⚑\u{2009}")
                flag.link = URL(string: "openbean-mark://\(Int((m * 100).rounded()))")
                flag.foregroundColor = .orange
                out += flag
            }
            guard !text.isEmpty else { continue }
            previous = text
            if wearer, seg.isWearer == true, !words.isEmpty { out += WearerMark.prefix }
            var piece = AttributedString()
            if let sound = seg.sound, !sound.isEmpty {
                var cue = AttributedString("[\(sound)]" + (words.isEmpty ? "" : " "))
                cue.inlinePresentationIntent = .emphasized
                piece += cue
            }
            piece += AttributedString(words)
            piece.link = URL(string: "openbean-seek://\(first + k)")
            if first + k == current {
                piece.foregroundColor = .accentColor
                piece.backgroundColor = Color.accentColor.opacity(0.14)
            }
            out += piece
        }
        return out
    }
}

// MARK: - 播放

/// 播放条：播放键 + 波形（已播放部分着色，点哪里跳到哪里）+ 时间
struct PlayerStrip: View {
    @Bindable var player: PlayerModel
    let peaks: [Float]?

    var body: some View {
        HStack(spacing: 12) {
            Button { player.toggle() } label: {
                Image(systemName: player.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.accentColor))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .help("Play / Pause (Space)")

            WaveScrubber(peaks: peaks ?? [], progress: player.duration > 0 ? player.time / player.duration : 0) { f in
                player.seek(f * player.duration)
            }
            .frame(height: 40)

            Text("\(LibraryStore.clock(player.time)) / \(LibraryStore.clock(player.duration))")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(minWidth: 84, alignment: .trailing)
        }
    }
}

struct WaveScrubber: View {
    let peaks: [Float]
    let progress: Double
    let seek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let n = max(Int(w / 3), 1)
            let bins = resample(n)
            ZStack(alignment: .leading) {
                bars(bins, w: w, h: h).foregroundStyle(Color.secondary.opacity(0.35))
                bars(bins, w: w, h: h).foregroundStyle(Color.accentColor)
                    .mask(alignment: .leading) { Rectangle().frame(width: w * progress) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in seek(min(max(v.location.x / w, 0), 1)) })
        }
    }

    private func bars(_ bins: [Float], w: CGFloat, h: CGFloat) -> some View {
        Canvas { ctx, size in
            let step = size.width / CGFloat(max(bins.count, 1))
            for (i, v) in bins.enumerated() {
                let bh = max(2, CGFloat(v) * size.height)
                let r = CGRect(x: CGFloat(i) * step, y: (size.height - bh) / 2, width: max(step - 1, 1), height: bh)
                ctx.fill(Path(roundedRect: r, cornerRadius: 1), with: .foreground)
            }
        }
    }

    private func resample(_ n: Int) -> [Float] {
        guard !peaks.isEmpty else { return Array(repeating: 0.08, count: n) }
        return (0..<n).map { i in
            let a = i * peaks.count / n, b = max(a + 1, (i + 1) * peaks.count / n)
            return peaks[a..<min(b, peaks.count)].max() ?? 0
        }
    }
}

/// The detail pane while several recordings are selected.
struct SelectedRecordings: View {
    let ids: Set<UInt32>
    let library: LibraryStore
    @State private var cloudRequest: CloudRequest?

    private var recordings: [Recording] { library.recordings.filter { ids.contains($0.id) } }

    var body: some View {
        let eligible = recordings.filter(library.canRequestCloudTranscript)
        let total = recordings.reduce(0) { $0 + $1.duration }
        ContentUnavailableView {
            Label("^[\(recordings.count) recording](inflect: true) selected", systemImage: "waveform")
        } description: {
            Text(LibraryStore.clock(total)).monospacedDigit()
        } actions: {
            Button("Transcribe in the cloud…") { cloudRequest = CloudRequest(recordings) }
                .disabled(eligible.isEmpty)
        }
        .sheet(item: $cloudRequest) { CloudTranscriptionSheet(request: $0, library: library) }
    }
}
