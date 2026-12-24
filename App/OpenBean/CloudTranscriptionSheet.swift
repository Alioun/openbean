// SPDX-License-Identifier: Apache-2.0

import OpenBeanVoice
import SwiftUI

extension CloudTranscriptionProvider {
    var name: String {
        switch self {
        case .deepgram: "Deepgram EU"
        case .openAI: "OpenAI API"
        case .codex: "GPT-6.3 Astra"
        }
    }

    var pricePerMinute: Double? {
        switch self {
        case .deepgram: 0.0052
        case .openAI: 0.0045
        case .codex: nil
        }
    }

    var account: String { "cloudTranscription.\(rawValue)" }
}

/// What the sheet asks for: new recordings, or a paused batch the user confirms again.
struct CloudRequest: Identifiable {
    enum Kind {
        case recordings([Recording])
        case resume(CloudBatch)
    }

    let id = UUID()
    let kind: Kind

    init(_ recordings: [Recording]) { kind = .recordings(recordings) }
    init(resuming batch: CloudBatch) { kind = .resume(batch) }
}

/// One confirmation for one or many recordings: provider, count, duration, cost and privacy.
/// The work itself runs in the app's cloud queue, which outlives this sheet.
struct CloudTranscriptionSheet: View {
    static let retryDisclosure = String(localized: "If a section's result gets lost on the way back, OpenBean sends that section once more. The provider may charge for both attempts.")

    let request: CloudRequest
    let library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    private struct Credentials {
        let provider: CloudTranscriptionProvider
        let savedKey: String?
        var key: String
        var remember = false
        var checkedRetention = false
        var codex: CloudIdentity?

        init(_ provider: CloudTranscriptionProvider, savedKey: String? = nil) {
            self.provider = provider
            self.savedKey = savedKey
            key = savedKey ?? ""
        }

        var apiKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    @State private var error: String?
    @State private var credentials = Credentials(.codex)
    @State private var confirmRemoveKey = false
    @State private var probeAttempt = 0
    @State private var probeFailed = false
    @State private var allowsPrivate = false

    private var provider: CloudTranscriptionProvider { credentials.provider }

    private var resuming: CloudBatch? {
        if case .resume(let batch) = request.kind { return batch }
        return nil
    }

    private var asked: [Recording] {
        if case .recordings(let recordings) = request.kind { return recordings }
        return []
    }

    /// Recordings already queued, busy or without audio stay out of the batch.
    private var available: [Recording] { asked.filter(library.canRequestCloudTranscript) }
    /// Those with a private conversation also stay out until the user allows them.
    private var eligible: [Recording] { available.filter { allowsPrivate || !library.conversations.holdsPrivate($0.id) } }

    private var waitingJobs: [CloudJob] { resuming?.jobs.filter { $0.status == .waiting } ?? [] }
    private var remainingJobs: [CloudJob] { waitingJobs.filter { allowsPrivate || !library.cloud.needsPermission($0) } }

    private var privateCount: Int {
        resuming == nil ? available.filter { library.conversations.holdsPrivate($0.id) }.count
            : waitingJobs.filter(library.cloud.needsPermission).count
    }

    private var privateWarning: String {
        switch (allowsPrivate, privateCount) {
        case (false, 1): String(localized: "One recording holds a private conversation and stays out.")
        case (false, let n): String(localized: "\(n) recordings hold a private conversation and stay out.")
        case (true, 1): String(localized: "One recording holds a private conversation and will be sent in full.")
        case (true, let n): String(localized: "\(n) recordings hold a private conversation and will be sent in full.")
        }
    }

    private var count: Int { resuming == nil ? eligible.count : remainingJobs.count }

    /// Audio still to send. A resumed recording skips its finished sections.
    private var seconds: Double {
        if resuming != nil {
            return remainingJobs.reduce(0) { $0 + max(0, $1.duration - Double($1.resume.nextSample) / 16_000) }
        }
        return eligible.reduce(0) { $0 + $1.duration }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Divider()
            setup
            if privateCount > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    warning(privateWarning)
                    Toggle("Send private conversations too", isOn: $allowsPrivate).toggleStyle(.checkbox)
                }
            }
            if let error {
                warning(error)
            } else if count == 0, privateCount == 0 {
                warning(String(localized: "This recording is unavailable for cloud transcription."))
            } else if resuming == nil, available.count < asked.count {
                let skipped = asked.count - available.count
                Text("\(skipped) of the selected recordings stay out. They are already queued, transcribing or have no audio on this Mac.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(resuming == nil ? String(localized: "Send to \(provider.name)") : String(localized: "Continue with \(provider.name)"),
                       action: send)
                    .keyboardShortcut(nil)
                    .disabled(!canSend)
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if let batch = resuming, batch.provider != .codex { select(batch.provider) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(resuming == nil ? "Transcribe in the cloud" : "Continue cloud transcription").font(.headline)
            HStack(alignment: .firstTextBaseline) {
                if resuming != nil {
                    Text("^[\(count) recording](inflect: true) left")
                } else if asked.count == 1, let recording = asked.first {
                    Text(recording.displayTitle).lineLimit(2).help(recording.displayTitle)
                } else {
                    Text("^[\(count) recording](inflect: true)")
                }
                Spacer()
                Text(LibraryStore.clock(seconds)).monospacedDigit()
            }
        }
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var setup: some View {
        if resuming == nil {
            Picker("Provider", selection: Binding(get: { provider }, set: select)) {
                ForEach(CloudTranscriptionProvider.allCases, id: \.self) { service in
                    Text(service.name).tag(service)
                }
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
        }

        VStack(alignment: .leading, spacing: 6) {
            if resuming != nil, provider == .codex {
                Text("Astra receives the remaining audio, including any Heart mode dictation. Each section can include up to 16 seconds of earlier audio to match speakers. Only the same verified account can receive examples from before this pause.")
            } else if resuming != nil {
                Text("OpenBean sends only the audio it hasn't transcribed yet to \(provider.name). This includes any dictation captured in Heart mode.")
            } else if count > 1 {
                Text("OpenBean sends \(count) full recordings to \(provider.name), one at a time. They include any dictation captured in Heart mode.")
            } else {
                Text("Send the full recording to \(provider.name). This includes any dictation captured in Heart mode.")
            }
            if let price = provider.pricePerMinute {
                let rate = price.formatted(.currency(code: "USD").precision(.fractionLength(4)))
                Text("About \(estimate(price)) at \(rate) per minute. The provider bills your API account separately. Actual charges may vary.")
                    .font(.callout)
            }
            if provider == .deepgram {
                Text("If the response goes missing, OpenBean retries once with the entire recording. Deepgram may charge for both attempts.")
                    .font(.callout)
            } else {
                Text(verbatim: Self.retryDisclosure)
                    .font(.callout)
            }
            Text("New transcripts are saved as they finish. A replacement waits in the cloud queue until you review it.")
                .font(.callout)
        }
        .fixedSize(horizontal: false, vertical: true)

        if provider != .codex { apiKeyEntry }

        VStack(alignment: .leading, spacing: 8) {
            switch provider {
            case .deepgram:
                Text("Deepgram processes audio in the EU. OpenBean opts out of model training on every request. Deepgram keeps usage data and discards the audio and transcript after responding.")
                Link(destination: URL(string: "https://developers.deepgram.com/trust-security/your-data")!) {
                    Text("Deepgram data policy").underline()
                }
                .buttonStyle(.plain)
                .tint(.primary)
            case .openAI:
                Text("OpenAI lists no audio or transcript retention for this endpoint. Formal Zero Data Retention requires OpenAI approval. OpenBean can't verify your project settings.")
                Link(destination: URL(string: "https://platform.openai.com/settings/organization/data-controls/data-retention")!) {
                    Text("OpenAI data controls").underline()
                }
                .buttonStyle(.plain)
                .tint(.primary)
                Toggle("I checked my OpenAI project's retention settings", isOn: $credentials.checkedRetention)
                    .toggleStyle(.checkbox).font(.body)
            case .codex:
                Text("Astra labels speakers and notes changes in tone. It uses the Codex account and provider on this Mac. Audio counts toward your plan and may incur provider charges.")
                Text("API Zero Data Retention does not apply. Turning off model training still allows the provider to retain audio and text.")
                Link(destination: URL(string: "https://developers.openai.com/codex/auth/")!) {
                    Text("Codex account and data controls").underline()
                }
                .buttonStyle(.plain)
                .tint(.primary)
                VStack(alignment: .leading, spacing: 8) {
                    if let identity = credentials.codex, let id = identity.codexProvider {
                        Toggle("I accept the retention policy of my Codex provider (\(id))", isOn: $credentials.checkedRetention)
                            .toggleStyle(.checkbox).font(.body)
                        if let gateway = identity.gatewayURL {
                            Text("This batch goes to \(gateway). OpenBean can't detect account changes behind the gateway.")
                        } else if !identity.isVerified {
                            Text("Codex doesn't report which account is signed in. If OpenBean quits before the queue finishes, it asks again before it continues.")
                        } else if let batch = resuming, batch.identity != identity {
                            Text("OpenBean couldn't match this Codex account to the one that started the batch.")
                        }
                    } else if probeFailed {
                        Button("Check Codex again") { probeAttempt += 1 }
                    } else {
                        Text("Checking Codex audio support…")
                    }
                }
                .task(id: probeAttempt) { await checkCodex() }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var apiKeyEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("API key")
                SecureField("API key", text: keyBinding(for: provider), prompt: Text(verbatim: ""))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .id(provider)
                if credentials.savedKey != nil {
                    Button("Remove saved key…", role: .destructive) { confirmRemoveKey = true }
                        .confirmationDialog("Remove the saved \(provider.name) API key?", isPresented: $confirmRemoveKey,
                                            titleVisibility: .visible) {
                            Button("Remove saved key", role: .destructive, action: removeKey)
                            Button("Cancel", role: .cancel) {}
                                .keyboardShortcut(.defaultAction)
                        } message: {
                            Text("This deletes the Keychain copy on this Mac. OpenBean can't recover it. The key stays active with the provider.")
                        }
                }
            }
            if credentials.savedKey == nil {
                Toggle("Save this key in Keychain after transcription", isOn: $credentials.remember)
                    .toggleStyle(.checkbox)
            }
        }
    }

    private func estimate(_ price: Double) -> String {
        let cost = seconds / 60 * price
        let cent = 0.01.formatted(.currency(code: "USD"))
        return cost < 0.01 ? "<\(cent)" : cost.formatted(.currency(code: "USD"))
    }

    private var canSend: Bool {
        guard count > 0 else { return false }
        switch provider {
        case .codex: return credentials.codex != nil && credentials.checkedRetention
        case .openAI: return credentials.checkedRetention && !credentials.apiKey.isEmpty
        case .deepgram: return !credentials.apiKey.isEmpty
        }
    }

    private func select(_ service: CloudTranscriptionProvider) {
        guard service != .codex || provider != .codex else { return }
        credentials = Credentials(service, savedKey: service == .codex ? nil : Keychain.get(service.account))
        error = nil
    }

    private func checkCodex() async {
        guard credentials.codex == nil else { return }
        if probeFailed { error = nil }
        probeFailed = false
        do {
            let identity = try await CodexAudioTranscriber.configuredIdentity()
            guard !Task.isCancelled, provider == .codex else { return }
            credentials.codex = identity
            // Only this exact verified account keeps an earlier acceptance.
            credentials.checkedRetention = library.cloud.state.isApproved(identity)
        } catch {
            guard !Task.isCancelled, provider == .codex else { return }
            probeFailed = true
            self.error = CloudTranscriptionError.message(for: error)
        }
    }

    private func keyBinding(for service: CloudTranscriptionProvider) -> Binding<String> {
        Binding {
            provider == service ? credentials.key : ""
        } set: { value in
            guard provider == service, value != credentials.key else { return }
            credentials.key = value
            credentials.checkedRetention = false
            credentials.remember = false
            error = nil
        }
    }

    private func removeKey() {
        let replacement = credentials.apiKey == credentials.savedKey ? "" : credentials.key
        Keychain.set("", for: provider.account)
        select(provider)
        if credentials.savedKey != nil {
            error = String(localized: "Couldn't remove the saved key. Check Keychain access.")
        } else {
            credentials.key = replacement
        }
    }

    private func send() {
        guard canSend else { return }
        let identity = provider == .codex ? credentials.codex : CloudIdentity(provider: provider)
        guard let identity else { return }
        let queue = library.cloud
        if let batch = resuming {
            queue.resume(batch.id, identity: identity, apiKey: credentials.apiKey, rememberKey: credentials.remember,
                         allowsPrivate: allowsPrivate)
        } else if queue.enqueue(eligible, identity: identity, apiKey: credentials.apiKey, rememberKey: credentials.remember,
                                allowsPrivate: allowsPrivate) == 0 {
            error = String(localized: "This recording is unavailable for cloud transcription.")
            return
        }
        dismiss()
        openWindow(id: CloudQueueView.windowID)
        bringToFront(CloudQueueView.windowID)
    }
}

/// A replacement never overwrites the current transcript without the user's choice.
struct CloudReviewSheet: View {
    struct Item: Identifiable {
        let batch: UUID
        let recording: UInt32
        var id: String { "\(batch)-\(recording)" }
    }

    let item: Item
    let queue: CloudQueue
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CloudTranscriptDraft?
    @State private var error: String?
    @State private var showPrevious = false
    @State private var confirmDiscard = false

    private var job: CloudJob? { queue.job(item.batch, item.recording) }
    private var provider: CloudTranscriptionProvider {
        queue.state.batches.first { $0.id == item.batch }?.provider ?? .codex
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Review the new transcript").font(.headline)
                HStack(alignment: .firstTextBaseline) {
                    Text(job?.title ?? "").lineLimit(2).help(job?.title ?? "")
                    Spacer()
                    Text(LibraryStore.clock(job?.duration ?? 0)).monospacedDigit()
                }
            }
            Divider()
            if let draft {
                preview(draft)
            } else if let words = job?.resume.segments, !words.isEmpty {
                // The words can't be saved any more, but they stay readable until the user discards them.
                list(words)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 12) {
                Button("Discard new transcript…", role: .destructive) { confirmDiscard = true }
                    .disabled(job?.status != .transcribed)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Replace transcript", action: save)
                    .keyboardShortcut(nil)
                    .disabled(draft == nil || showPrevious)
            }
        }
        .padding(24)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .task { load() }
        .onChange(of: job == nil) { _, removed in
            if removed { draft = nil; dismiss() }
        }
        .confirmationDialog("Discard the new transcript for \(job?.title ?? "")?", isPresented: $confirmDiscard,
                            titleVisibility: .visible) {
            Button("Discard new transcript", role: .destructive) {
                queue.discard(item.batch, item.recording)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("The current transcript stays. Getting this transcript again means sending the recording again.")
        }
    }

    private func load() {
        do {
            draft = try queue.draft(item.batch, item.recording)
            error = nil
        } catch {
            draft = nil
            self.error = CloudTranscriptionError.message(for: error)
        }
    }

    @ViewBuilder private func preview(_ draft: CloudTranscriptDraft) -> some View {
        Picker("Transcript", selection: $showPrevious) {
            Text("Current").tag(true)
            Text("New from \(provider.name)").tag(false)
        }
        .pickerStyle(.radioGroup)
        .horizontalRadioGroupLayout()
        list(showPrevious ? draft.original : draft.segments)
        VStack(alignment: .leading, spacing: 4) {
            if provider != .deepgram { Text("Timestamps are approximate.") }
            Text("Saving the new transcript applies your summary and diary settings.")
        }
        .font(.callout)
    }

    private func list(_ segments: [TranscriptSegment]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(segments.indices, id: \.self) { index in
                    let segment = segments[index]
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(LibraryStore.clock(segment.start))
                            .font(.caption.monospacedDigit())
                        VStack(alignment: .leading, spacing: 4) {
                            if let title = segment.speakerTitle {
                                Text(title).font(.callout.weight(.semibold))
                            }
                            Text(segment.annotatedText(segment.text)).textSelection(.enabled)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 300)
    }

    private func save() {
        guard let draft else { return }
        do {
            try queue.save(item.batch, draft)
            dismiss()
        } catch {
            if case CloudDraftError.changed = error { load() }
            self.error = CloudTranscriptionError.message(for: error)
        }
    }
}

extension CloudTranscriptionError {
    static func message(for error: Error) -> String {
        switch error {
        case is CancellationError: String(localized: "Transcription cancelled.")
        case CloudDraftError.changed: String(localized: "The recording or its transcript changed. Send the recording again to get a matching transcript.")
        case CloudDraftError.cannotSave: String(localized: "Couldn't save the transcript. Check available disk space and try again.")
        case CloudTranscriptionError.invalidKey: String(localized: "The API key was rejected. Check the key and its permissions.")
        case CloudTranscriptionError.rateLimited: String(localized: "The provider's request limit was reached. Try again later.")
        case CloudTranscriptionError.rejected: String(localized: "The provider rejected this recording. Check its size and your account limits.")
        case CloudTranscriptionError.invalidAudio: String(localized: "The audio couldn't be read. Check the recording on this Mac.")
        case CloudTranscriptionError.noSpeech: String(localized: "No speech found. Check the recording before sending it again.")
        case CloudTranscriptionError.invalidResponse: String(localized: "The provider returned an unreadable transcript. Try again later.")
        case CloudTranscriptionError.unavailable: String(localized: "The provider is unavailable. Check your connection and try again.")
        case CloudTranscriptionError.codexUnavailable: String(localized: "Codex couldn't transcribe this recording. Check the Codex installation, audio support, sign-in and usage limits.")
        case CloudTranscriptionError.codexProviderChanged: String(localized: "OpenBean couldn't match the Codex provider or gateway address. Uploads stopped. Check the destination before retrying. To change it for sync, reselect Astra in General settings.")
        case CloudTranscriptionError.codexAccountChanged: String(localized: "The Codex account changed. No audio went to the new account. Check its retention policy before you continue. To change the account for sync, reselect Astra in General settings.")
        default: String(localized: "Transcription failed. Check your connection and try again.")
        }
    }
}
