// SPDX-License-Identifier: Apache-2.0

import AppKit
import OpenBeanLibrary
import SwiftUI

/// Settings → General: the folders that get a note for each conversation
struct VaultSettingsSection: View {
    let settings: Settings
    let vault: VaultService

    var body: some View {
        Section {
            VaultRows(kind: .obsidian, vault: vault)
            VaultRows(kind: .markdown, vault: vault)
        } header: {
            Text("Notes for each conversation")
        } footer: {
            Group {
                if settings.mode.writesDiary {
                    Text("OpenBean writes a note for each conversation, its transcript, the diary and your open to-dos into a folder named OpenBean. It starts with recordings made after you turn this on. They no longer get the notes above. If you already recorded that day, the diary starts with the next day. A note you edit stays as you left it.")
                } else {
                    Text("OpenBean writes a note for each conversation, its transcript and your open to-dos into a folder named OpenBean. It starts with recordings made after you turn this on. They no longer get the notes above. A note you edit stays as you left it.\n\nEach new conversation is also summarised with the model chosen in AI & agents.")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .id(SettingsAnchor.vault)
    }
}

/// One destination: its switch, and while it is on its folder and what became of the notes
private struct VaultRows: View {
    let kind: NoteDestination.Kind
    let vault: VaultService
    @State private var isChanging = false
    @State private var isChecking = false
    /// Why the folder the user just picked can't be used
    @State private var refusal: VaultService.Problem?

    private var destination: NoteDestination? { vault.destination(kind) }
    private var isOn: Bool { destination?.isOn == true }

    var body: some View {
        Toggle(isOn: Binding(get: { isOn || isChanging }, set: turn)) {
            switch kind {
            case .obsidian:
                Text("Write notes to an Obsidian vault")
            case .markdown:
                Text("Write notes to a folder of Markdown files")
                Text("For other editors. The notes link to each other with standard Markdown links.")
            }
        }
        .disabled(isChanging)

        if isOn || refusal != nil {
            LabeledContent {
                HStack(spacing: 8) {
                    Text(destination.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? String(localized: "Not chosen"))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        // The form puts the row on two lines when the ideal width of a long path doesn't fit.
                        .frame(idealWidth: 320, maxWidth: .infinity, alignment: .trailing)
                        .help(destination?.path ?? "")
                    Button("Choose…", action: choose).disabled(isChanging)
                    Button("Show in Finder") {
                        if let destination { NSWorkspace.shared.open(URL(fileURLWithPath: destination.path)) }
                    }
                    .disabled(destination == nil)
                }
            } label: {
                switch kind {
                case .obsidian: Text("Vault")
                case .markdown: Text("Folder")
                }
            }
        }

        if isChecking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking the folder…").foregroundStyle(.secondary)
            }
        } else if let refusal {
            VaultProblemLabel(problem: refusal)
        }
        if let destination, isOn, let status = vault.status[destination.id] {
            VaultStatusRows(destination: destination, status: status, vault: vault)
        }
    }

    private func turn(_ on: Bool) {
        if !on {
            vault.turnOff(kind)
            refusal = nil
        } else if destination == nil {
            choose()
        } else {
            isChecking = true
            change { try await vault.reconnect(kind) }
        }
    }

    private func choose() {
        change {
            guard let folder = await pick() else { return }
            isChecking = true
            try await vault.connect(folder, kind: kind)
        }
    }

    private func change(_ work: @escaping @MainActor () async throws -> Void) {
        isChanging = true
        Task {
            do {
                try await work()
                if isChecking { refusal = nil }
            } catch {
                let problem = VaultService.Problem(error)
                refusal = problem
                AccessibilityNotification.Announcement(problem.message).post()
            }
            (isChanging, isChecking) = (false, false)
        }
    }

    /// A sheet, so that syncing goes on while it is open
    private func pick() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = kind == .markdown
        panel.prompt = String(localized: "Choose")
        panel.message = switch kind {
        case .obsidian: String(localized: "Choose your Obsidian vault.")
        case .markdown: String(localized: "Choose a folder for the notes.")
        }
        if let destination { panel.directoryURL = URL(fileURLWithPath: destination.path) }
        let answer = if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return answer == .OK ? panel.url : nil
    }
}

/// How many notes there are, and which ones need the user
private struct VaultStatusRows: View {
    let destination: NoteDestination
    let status: VaultService.Status
    let vault: VaultService

    var body: some View {
        if let problem = status.problem {
            HStack(spacing: 12) {
                VaultProblemLabel(problem: problem)
                Spacer(minLength: 0)
                if status.isWriting { ProgressView().controlSize(.small) }
                Button("Try again") { vault.retry() }.disabled(status.isWriting)
            }
        }
        LabeledContent("Notes") {
            let count = (status.paths ?? [:]).values.count { !$0.isEmpty }
            if status.isWriting, status.problem == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Writing…")
                }
            } else if count == 0 {
                Text("Start with the next recording")
            } else {
                Text(count, format: .number).monospacedDigit()
            }
        }
        if !status.backlog.edited.isEmpty {
            files(status.backlog.edited.keys) {
                Text("Notes you edited")
                Text("OpenBean no longer updates them.")
            }
        }
        if !status.backlog.stillPrivate.isEmpty {
            files(status.backlog.stillPrivate.keys) {
                Text("Transcripts that may have private speech")
                Text("OpenBean doesn't remove files that were changed, moved or copied.")
            }
        }
    }

    private func files(_ paths: some Collection<String>, @ViewBuilder label: () -> some View) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(paths.count, format: .number).monospacedDigit()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(vault.urls(paths, in: destination)) }
            }
        } label: { label() }
    }
}

private struct VaultProblemLabel: View {
    let problem: VaultService.Problem

    var body: some View {
        Label {
            Text(problem.message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
        }
        .font(.callout)
    }
}

/// In the sidebar while notes can't be written, so that the user hears of it without opening Settings
struct VaultWarning: View {
    let vault: VaultService
    let nav: Navigator

    var body: some View {
        if vault.hasProblem {
            Button { nav.open(SettingsRoute(.vault)) } label: {
                Label {
                    Text("Notes not written")
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show the problem in Settings")
        }
    }
}

extension VaultService.Problem {
    /// What is wrong, and what the user can do about it
    var message: String {
        switch self {
        case let .folder(problem): return problem.message
        case let .files(paths):
            let names = paths.prefix(3).map { ($0 as NSString).lastPathComponent }.formatted(.list(type: .and))
            return paths.count > 3
                ? String(localized: "\(paths.count) notes couldn't be written, among them \(names). Check that the files aren't locked.")
                : String(localized: "Couldn't write \(names). Check that the file isn't locked.")
        case let .recordings(count):
            return count == 1
                ? String(localized: "OpenBean can't read one of its recordings right now. Its notes stay as they are until it can, even if the recording is private.")
                : String(localized: "OpenBean can't read \(count) of its recordings right now. Their notes stay as they are until it can, even if the recordings are private.")
        case .other: return String(localized: "The notes couldn't be written. OpenBean keeps track of what's missing.")
        }
    }
}

private extension VaultProblem {
    var message: String {
        switch self {
        case .missing:
            return String(localized: "The folder can't be found. Connect its disk or put it back, or choose another folder. OpenBean writes the missing notes then.")
        case let .unreadable(path):
            return path.isEmpty ? String(localized: "macOS doesn't let OpenBean read this folder. Allow it in System Settings → Privacy & Security → Files & Folders.")
                                : String(localized: "OpenBean can't read “\(path)”. Change its permissions in Finder, then try again.")
        case .notAVault:
            return String(localized: "This folder isn't an Obsidian vault. Choose the folder that you open as a vault in Obsidian.")
        case let .readOnly(path):
            return path.isEmpty ? String(localized: "OpenBean can't write to this folder. Change its permissions in Finder or choose another folder.")
                                : String(localized: "OpenBean can't write to “\(path)”. Change its permissions in Finder.")
        case let .notDownloaded(path):
            return path.isEmpty ? String(localized: "This folder is in iCloud and not on this Mac. Download it in Finder, then try again.")
                                : String(localized: "“\(path)” is in iCloud and not on this Mac. Download it in Finder, then try again.")
        case .unsafeDisk:
            return String(localized: "This disk can't replace a file without a risk to your changes. Choose a folder on this Mac.")
        case .alreadyUsed:
            return String(localized: "OpenBean already writes the other notes to this folder. Choose a different one.")
        case let .blocked(path):
            return String(localized: "OpenBean needs a folder at “\(path)”, but there's a file or a link. Rename or move it.")
        case .lostPrivateTimes:
            return String(localized: "OpenBean can't read what was private in recordings you deleted, so it writes no notes. Restore “deleted-private-times.json” in its library from a backup.")
        }
    }
}
