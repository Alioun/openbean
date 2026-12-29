// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
import SwiftUI
#if os(macOS)
import AppKit
#endif

extension ConversationLabel {
    var title: String {
        switch self {
        case .personal: return String(localized: "Personal")
        case .work: return String(localized: "Work")
        case .private: return String(localized: "Private")
        }
    }

    var icon: String {
        switch self {
        case .personal: return "person"
        case .work: return "briefcase"
        case .private: return "lock"
        }
    }
}

/// Shows and changes the label of one conversation. A private one also says what that means for its summary
/// and for text that already left the device.
struct ConversationLabelControl: View {
    let library: LibraryStore
    let recording: UInt32
    let conversation: Conversation
    /// The conversation whose new label couldn't be saved
    @State private var unsaved: ConversationRef?

    private static let notSaved =
        String(localized: "Couldn't save the label, so the old one still applies. Check available disk space and try again.")

    private var notes: NoteService { library.notes }
    private var ref: ConversationRef { .init(recording: recording, uid: conversation.uid) }
    private var name: String {
        conversation.summary.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? conversation.clockRange
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Label").foregroundStyle(.secondary).accessibilityHidden(true)
                Picker(selection: Binding(get: { conversation.label?.value ?? .personal }, set: save)) {
                    ForEach(ConversationLabel.allCases, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0) }
                } label: {
                    Text("Label of “\(name)”")
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
            #if os(iOS)
            .frame(minHeight: 44)
            #endif
            if unsaved == ref {
                Label(Self.notSaved, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if conversation.isPrivate { privateNotes }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save(_ label: ConversationLabel) {
        unsaved = notes.setLabel(ref, label) ? nil : ref
        if unsaved != nil { AccessibilityNotification.Announcement(Self.notSaved).post() }
    }

    @ViewBuilder private var privateNotes: some View {
        if conversation.label?.source == .unreadable {
            line("OpenBean couldn't read this conversation's saved label, so it counts as private until you pick another one.",
                 icon: "exclamationmark.triangle")
        }
        if notes.wasSent(conversation, of: recording) {
            line("Text from this conversation already went to a cloud service. What was sent stays there.", icon: "icloud")
        }
        if notes.canSummarizeAnyway(conversation, of: recording) {
            line("\(NoteService.noSummaryText) “Summarise anyway” sends this conversation to the LLM service set in Settings for this one summary.", icon: "text.badge.xmark")
            Button("Summarise anyway") { notes.summarizeAnyway(ref) }
                .buttonStyle(.bordered)
                .disabled(notes.summarizing[recording] != nil)
                .accessibilityLabel(Text("Summarise “\(name)” anyway"))
        }
    }

    private func line(_ text: LocalizedStringKey, icon: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon) }
            .foregroundStyle(.secondary)
    }
}

/// The summary of a private conversation that the summary of its recording leaves out. Nothing when that one covers it.
struct LeftOutSummary: View {
    let library: LibraryStore
    let recording: UInt32
    let conversation: Conversation

    var body: some View {
        if conversation.isPrivate, let s = conversation.summary, !s.summary.isEmpty, library.notes.leavesOut(conversation, recording) {
            VStack(alignment: .leading, spacing: 6) {
                heading("Summary")
                Text(s.summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if !s.keyPoints.isEmpty {
                    heading("Key points").padding(.top, 6)
                    ForEach(Array(s.keyPoints.enumerated()), id: \.offset) { _, t in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "•").foregroundStyle(.secondary)
                            Text(t).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func heading(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
}

/// Lists the written notes that may still quote a private conversation of this recording. Empty when there are none.
struct NotesQuotingPrivate: View {
    let library: LibraryStore
    let recording: UInt32
    @State private var urls: [URL] = []

    private struct Trigger: Hashable { let recording: UInt32, labels, notes: Int, left: [URL] }

    var body: some View {
        // An empty Group never runs its task, so the stack is always there
        VStack(alignment: .leading, spacing: 8) {
            if !urls.isEmpty {
                Label {
                    Text("These notes may still quote a private conversation. OpenBean left them as they are, because they were changed or copied, you chose another folder since, or the file couldn't be saved.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "doc.badge.ellipsis")
                }
                .foregroundStyle(.secondary)
                ForEach(urls, id: \.self) { url in
                    #if os(macOS)
                    Button(url.lastPathComponent) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .buttonStyle(.link)
                        .help("Show in Finder")
                        .accessibilityHint(Text("Show in Finder"))
                    #else
                    Text(verbatim: url.lastPathComponent)
                    #endif
                }
            }
        }
        .font(.callout)
        .task(id: Trigger(recording: recording, labels: library.conversations.revision, notes: library.notes.revision,
                          left: library.notes.vault.transcriptsLeft(of: recording))) {
            urls = library.notes.notesQuotingPrivate(recording)
        }
    }
}
