// SPDX-License-Identifier: Apache-2.0

import OpenBeanVoice
import SwiftUI

/// The cloud queue's own window. Closing it changes nothing about the queue.
struct CloudQueueView: View {
    static let windowID = "cloud-queue"

    let library: LibraryStore
    @State private var reviewing: CloudReviewSheet.Item?
    @State private var resuming: CloudRequest?
    @State private var confirmClear = false
    @State private var asking: CloudReviewSheet.Item?

    private var queue: CloudQueue { library.cloud }

    var body: some View {
        VStack(spacing: 0) {
            if queue.saveFailed {
                HStack(spacing: 12) {
                    Label("Queue changes aren't saved. Free disk space and retry before quitting. Cancellations may be lost.",
                          systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry saving") { queue.retrySaving() }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            if queue.state.batches.isEmpty {
                ContentUnavailableView {
                    Label("No cloud transcriptions", systemImage: "icloud")
                } description: {
                    Text("Select recordings in the library, then choose Transcribe in the cloud.")
                }
            } else {
                List {
                    ForEach(queue.state.batches) { batch in
                        Section {
                            header(batch)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                            ForEach(batch.jobs) { job in row(batch, job) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 480, minHeight: 320)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Clear finished") {
                    if queue.state.hasSavedProgressToClear { confirmClear = true }
                    else { queue.removeFinished() }
                }
                .disabled(!queue.state.batches.contains { $0.jobs.contains { !$0.isOpen } })
                .confirmationDialog("Discard saved progress for failed and cancelled recordings?",
                                    isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Discard progress and clear finished", role: .destructive) {
                        queue.removeFinished(discardProgress: true)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Starting these recordings again will resend completed sections. The provider may charge for them again. Previews and saved transcripts stay.")
                }
            }
        }
        .sheet(item: $reviewing) { CloudReviewSheet(item: $0, queue: queue) }
        .sheet(item: $resuming) { CloudTranscriptionSheet(request: $0, library: library) }
    }

    private func header(_ batch: CloudBatch) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(batch.provider.name) · \(batch.created.formatted(date: .abbreviated, time: .shortened))")
                    .accessibilityAddTraits(.isHeader)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if batch.hasWaitingJobs {
                    if batch.hold != nil, !queue.checking.contains(batch.id) {
                        Button("Continue…") { resuming = CloudRequest(resuming: batch) }
                            .disabled(batch.automatic && !library.cloudLaneFree)
                    }
                    Button("Cancel remaining") { queue.cancelRemaining(batch.id) }
                        .help("Cancelling stops further uploads. The provider may still charge for audio it received.")
                }
            }
            if queue.checking.contains(batch.id) {
                Text("Checking the Codex connection…")
            } else if let hold = batch.hold, batch.hasWaitingJobs {
                switch hold {
                case .approval where batch.automatic && !library.cloudLaneFree:
                    Text("Waits until the recorder sync ends")
                case .approval where batch.automatic:
                    Text("Choose Continue to confirm where to send new recordings from sync.")
                case .approval:
                    Text("Choose Continue to confirm the account and provider.")
                case .unsavedChanges:
                    Text("OpenBean couldn't save the last queue changes. Check for cancelled recordings before you continue.")
                case .failed(let failure):
                    Label(CloudTranscriptionError.message(for: failure.error), systemImage: "exclamationmark.triangle")
                }
            }
            if let notice = queue.notices[batch.id] {
                Label(notice, systemImage: "exclamationmark.triangle")
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ batch: CloudBatch, _ job: CloudJob) -> some View {
        let running = queue.active?.batch == batch.id && queue.active?.recording == job.recordingID
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).font(.body.weight(.medium)).lineLimit(1).help(job.title)
                status(batch, job, running: running)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(LibraryStore.clock(job.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            actions(batch, job, running: running)
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder private func status(_ batch: CloudBatch, _ job: CloudJob, running: Bool) -> some View {
        switch job.status {
        case .waiting:
            if running {
                let fraction = library.cloudProgress[job.recordingID] ?? 0
                HStack(spacing: 8) {
                    ProgressView(value: fraction).frame(maxWidth: 160)
                        .accessibilityLabel(Text("Transcription progress"))
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                }
            } else if batch.hold != nil {
                Text("Paused")
            } else if library.syncRunning || library.wifiRunning {
                Text("Waits until the recorder sync ends")
            } else if job.resume.nextSample > 0 {
                Text("Continues at \(LibraryStore.clock(Double(job.resume.nextSample) / 16_000))")
            } else {
                Text("Waiting")
            }
        case .transcribed:
            if let problem = queue.problems[job.recordingID] {
                Label(problem, systemImage: "exclamationmark.triangle")
            } else {
                Text("Ready to review")
            }
        case .saved: Label("Saved", systemImage: "checkmark")
        case .discarded: Text("New transcript discarded")
        case .cancelled:
            Text(job.resume.nextSample > 0 ? String(localized: "Cancelled · Finished sections are kept") : String(localized: "Cancelled"))
        case .failed(let failure):
            Label(CloudTranscriptionError.message(for: failure.error), systemImage: "exclamationmark.triangle")
        }
    }

    @ViewBuilder private func actions(_ batch: CloudBatch, _ job: CloudJob, running: Bool) -> some View {
        switch job.status {
        case .waiting:
            Button("Cancel") { queue.cancel(batch.id, job.recordingID) }
                .help("Cancelling stops further uploads. The provider may still charge for audio it received.")
                .accessibilityLabel(Text("Cancel \(job.title)"))
        case .transcribed:
            Button("Review…") { reviewing = .init(batch: batch.id, recording: job.recordingID) }
                .accessibilityLabel(Text("Review \(job.title)"))
        case .cancelled, .failed:
            if !running, job.canRetry || job.status == .cancelled, !queue.owns(job.recordingID) {
                let item = CloudReviewSheet.Item(batch: batch.id, recording: job.recordingID)
                Button("Retry") {
                    if queue.needsPermission(job) { asking = item } else { retry(item) }
                }
                .accessibilityLabel(Text("Retry \(job.title)"))
                .confirmationDialog("Send a private conversation to \(batch.provider.name)?",
                                    isPresented: Binding(get: { asking?.id == item.id }, set: { if !$0 { asking = nil } }),
                                    titleVisibility: .visible) {
                    Button("Send anyway") { retry(item, allowsPrivate: true) }
                    Button("Cancel", role: .cancel) {}
                        .keyboardShortcut(.defaultAction)
                } message: {
                    Text("“\(job.title)” holds a private conversation. OpenBean sends the full recording.")
                }
            }
        case .saved, .discarded:
            EmptyView()
        }
    }
}

private extension CloudQueueView {
    func retry(_ item: CloudReviewSheet.Item, allowsPrivate: Bool = false) {
        if let held = queue.retry(item.batch, item.recording, allowsPrivate: allowsPrivate) { resuming = CloudRequest(resuming: held) }
    }
}

/// Where a recording's cloud request stands, in the detail pane. Opens the queue window.
struct CloudQueueNotice: View {
    let recording: Recording
    let library: LibraryStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let job = library.cloud.state.job(for: recording.id) {
            HStack(spacing: 12) {
                Label(text(job), systemImage: "icloud").font(.callout)
                Button("Show cloud queue") {
                    openWindow(id: CloudQueueView.windowID)
                    bringToFront(CloudQueueView.windowID)
                }
            }
        }
    }

    private func text(_ job: CloudJob) -> String {
        if job.status == .transcribed { return String(localized: "A new cloud transcript is ready to review.") }
        if library.cloud.active?.recording == recording.id { return String(localized: "Transcribing in the cloud…") }
        if library.cloud.state.batches.contains(where: { $0.hold != nil && $0.jobs.contains { $0.recordingID == recording.id && $0.isOpen } }) {
            return String(localized: "Cloud transcription is paused.")
        }
        return String(localized: "Waiting in the cloud queue.")
    }
}
