// SPDX-License-Identifier: Apache-2.0

import OpenBeanVoice
import SwiftUI

private extension CloudTranscriptionProvider {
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

struct CloudTranscriptionSheet: View {
    let recording: Recording
    let library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    private enum Phase {
        case setup(String? = nil)
        case sending(Task<Void, Never>)
        case preview(CloudTranscriptDraft, String? = nil)
    }

    private struct Credentials {
        let provider: CloudTranscriptionProvider
        let savedKey: String?
        var key: String
        var remember = false
        var checkedRetention = false
        var codexProvider: String?

        init(_ provider: CloudTranscriptionProvider, savedKey: String? = nil) {
            self.provider = provider
            self.savedKey = savedKey
            key = savedKey ?? ""
        }

        var apiKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    @State private var phase = Phase.setup()
    @State private var credentials = Credentials(.codex)
    @State private var showPrevious = false
    @State private var confirmRemoveKey = false
    @State private var probeAttempt = 0
    @State private var probeFailed = false

    private var provider: CloudTranscriptionProvider { credentials.provider }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Transcribe in the cloud").font(.headline)
                HStack(alignment: .firstTextBaseline) {
                    Text(recording.displayTitle).lineLimit(2).help(recording.displayTitle)
                    Spacer()
                    Text(LibraryStore.clock(recording.duration)).monospacedDigit()
                }
            }
            Divider()
            switch phase {
            case .setup(let error):
                setup
                if let error {
                    warning(error)
                } else if !library.canRequestCloudTranscript(for: recording) {
                    warning(String(localized: "This recording is unavailable for cloud transcription."))
                }
                HStack(spacing: 12) {
                    Spacer()
                    cancelButton
                    Button("Send to \(provider.name)", action: send)
                        .keyboardShortcut(nil)
                        .disabled(!canSend)
                }
            case .sending:
                ProgressView(value: library.cloudProgress[recording.id] ?? 0) {
                    Text("Transcribing with \(provider.name)…")
                }
                Text("Cancelling stops further uploads. The provider may still charge for audio it received.")
                    .font(.callout)
                HStack {
                    Spacer()
                    cancelButton
                }
            case .preview(let draft, let error):
                preview(draft)
                if let error { warning(error) }
                HStack(spacing: 12) {
                    Spacer()
                    Button("Discard", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(draft.original.isEmpty ? String(localized: "Save transcript") : String(localized: "Replace transcript")) {
                        apply(draft)
                    }
                    .keyboardShortcut(nil)
                    .disabled(showPrevious)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { cancelUpload() }
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) {
            cancelUpload()
            dismiss()
        }
        .keyboardShortcut(.cancelAction)
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var setup: some View {
        Picker("Provider", selection: Binding(get: { provider }, set: select)) {
            ForEach(CloudTranscriptionProvider.allCases, id: \.self) { service in
                Text(service.name).tag(service)
            }
        }
        .pickerStyle(.radioGroup)
        .horizontalRadioGroupLayout()

        VStack(alignment: .leading, spacing: 6) {
            Text("Send the full recording to \(provider.name) for a preview. This includes any dictation captured in Heart mode.")
            if let price = provider.pricePerMinute {
                let rate = price.formatted(.currency(code: "USD").precision(.fractionLength(4)))
                Text("About \(estimate(price)) at \(rate) per minute. The provider bills your API account separately. Actual charges may vary.")
                    .font(.callout)
            }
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
                    if let id = credentials.codexProvider {
                        Toggle("I accept the retention policy of my Codex provider (\(id))", isOn: $credentials.checkedRetention)
                            .toggleStyle(.checkbox).font(.body)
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
        let cost = recording.duration / 60 * price
        let cent = 0.01.formatted(.currency(code: "USD"))
        return cost < 0.01 ? "<\(cent)" : cost.formatted(.currency(code: "USD"))
    }

    private var canSend: Bool {
        guard library.canRequestCloudTranscript(for: recording) else { return false }
        switch provider {
        case .codex: return credentials.codexProvider != nil && credentials.checkedRetention
        case .openAI: return credentials.checkedRetention && !credentials.apiKey.isEmpty
        case .deepgram: return !credentials.apiKey.isEmpty
        }
    }

    private func select(_ service: CloudTranscriptionProvider) {
        guard service != .codex || provider != .codex else { return }
        credentials = Credentials(service, savedKey: service == .codex ? nil : Keychain.get(service.account))
        phase = .setup()
    }

    private func checkCodex() async {
        guard credentials.codexProvider == nil else { return }
        if probeFailed { phase = .setup() }
        probeFailed = false
        do {
            let id = try await CodexAudioTranscriber.configuredProvider()
            guard !Task.isCancelled, provider == .codex else { return }
            credentials.codexProvider = id
        } catch {
            guard !Task.isCancelled, provider == .codex else { return }
            probeFailed = true
            phase = .setup(CloudTranscriptionError.message(for: error))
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
            phase = .setup()
        }
    }

    private func removeKey() {
        let replacement = credentials.apiKey == credentials.savedKey ? "" : credentials.key
        Keychain.set("", for: provider.account)
        select(provider)
        if credentials.savedKey != nil {
            phase = .setup(String(localized: "Couldn't remove the saved key. Check Keychain access."))
        } else {
            credentials.key = replacement
        }
    }

    private func send() {
        guard case .setup = phase, canSend else { return }
        let request = credentials
        // Consent covers this attempt only. The CLI provider can change before a retry.
        credentials.checkedRetention = false
        credentials.codexProvider = nil
        phase = .sending(Task {
            do {
                try Task.checkCancellation()
                let draft = try await library.cloudTranscript(for: recording, provider: request.provider, apiKey: request.apiKey,
                                                             codexProvider: request.codexProvider)
                try Task.checkCancellation()
                var warning: String?
                if request.provider != .codex, request.remember {
                    let account = request.provider.account
                    // Another window may have saved a key while the upload was running.
                    Keychain.set(request.apiKey, for: account, replacing: false)
                    if Keychain.get(account) != request.apiKey {
                        warning = String(localized: "Couldn't save the key. Check Keychain access.")
                    }
                }
                credentials = Credentials(request.provider)
                phase = .preview(draft, warning)
            } catch {
                guard !Task.isCancelled else { return }
                phase = .setup(CloudTranscriptionError.message(for: error))
            }
        })
    }

    private func cancelUpload() {
        if case .sending(let task) = phase { task.cancel() }
    }

    @ViewBuilder private func preview(_ draft: CloudTranscriptDraft) -> some View {
        if draft.original.isEmpty {
            Text("Transcript from \(provider.name)").font(.headline)
        } else {
            Picker("Transcript", selection: $showPrevious) {
                Text("Previous").tag(true)
                Text("New from \(provider.name)").tag(false)
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
        }
        let segments = showPrevious ? draft.original : draft.segments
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
        .frame(height: 270)
        VStack(alignment: .leading, spacing: 4) {
            if provider != .deepgram { Text("Timestamps are approximate.") }
            Text("Saving the new transcript applies your summary and diary settings.")
        }
        .font(.callout)
    }

    private func apply(_ draft: CloudTranscriptDraft) {
        do {
            try library.applyCloudTranscript(draft)
            dismiss()
        } catch {
            phase = .preview(draft, CloudTranscriptionError.message(for: error))
        }
    }
}

extension CloudTranscriptionError {
    static func message(for error: Error) -> String {
        switch error {
        case is CancellationError: String(localized: "Transcription cancelled.")
        case CloudDraftError.changed: String(localized: "The recording changed. Open the recording and try again.")
        case CloudDraftError.cannotSave: String(localized: "Couldn't save the transcript. Check available disk space and try again.")
        case CloudTranscriptionError.invalidKey: String(localized: "The API key was rejected. Check the key and its permissions.")
        case CloudTranscriptionError.rateLimited: String(localized: "The provider's request limit was reached. Try again later.")
        case CloudTranscriptionError.rejected: String(localized: "The provider rejected the request. Check your account and billing.")
        case CloudTranscriptionError.invalidAudio: String(localized: "The audio couldn't be read. Check the recording on this Mac.")
        case CloudTranscriptionError.noSpeech: String(localized: "No speech found. Check the recording before sending it again.")
        case CloudTranscriptionError.invalidResponse: String(localized: "The provider returned an unreadable transcript. Try again later.")
        case CloudTranscriptionError.unavailable: String(localized: "The provider is unavailable. Check your connection and try again.")
        case CloudTranscriptionError.codexUnavailable: String(localized: "Codex couldn't transcribe this recording. Check the Codex installation, audio support, sign-in and usage limits.")
        case CloudTranscriptionError.codexProviderChanged: String(localized: "The Codex provider changed. No audio went to the new provider. Check its retention policy before retrying. To change the provider for sync, reselect Astra in General settings.")
        default: String(localized: "Transcription failed. Check your connection and try again.")
        }
    }
}
