# Changelog

This file lists the changes in Alioun's fork of OpenBean. The fork branches from
[imraywang/openbean](https://github.com/imraywang/openbean) at master
[`6f56b89`](https://github.com/imraywang/openbean/commit/6f56b8941c5ea57ce69bd9a1565b020ad2697d5c), which is 0.5.0
plus Recognise my voice, diary highlights and clean transcripts. Upstream's release notes up to 0.5.0 are in
[docs/release-notes](docs/release-notes) and on [upstream's releases page](https://github.com/imraywang/openbean/releases).

## Unreleased

The fork has no binary release yet. Build it from source as the [README](README.md#build-from-source) describes.

### Added

- **Firmware 03.5x and 03.6x.** `bin/openbean bind` binds an unbound recorder to the Mac and saves the binding key in
  `~/Library/Application Support/openbean/d3200-auth.json`. The app and the command-line tool then authenticate on
  every connection. The work comes from upstream [PR #3](https://github.com/imraywang/openbean/pull/3) by Verky Yi.
  Unbinding the recorder in the soundcore app erased its recordings in testing, as
  [docs/PROTOCOL.md](docs/PROTOCOL.md#8a-binding-key-authentication-firmware-035x--036x-) records.
- **German and English recordings.** `Scripts/install-parakeet.sh` installs Parakeet TDT 0.6B v3 for local
  recording transcription on the Mac. Add `--dev` for OpenBean Dev. Voice typing keeps SenseVoice.
- **GPT-6.3 Astra for new recordings.** Under **Settings → General → Recordings**, you can choose Astra for new
  downloads. OpenBean checks your Codex account and provider. If Codex reports no account, you can explicitly
  trust a local gateway address for sync or confirm each batch. Transcripts include speaker labels, timestamps,
  and cues for sounds and tone.
- **Cloud transcription queue.** Send selected recordings or all untranscribed recordings to Astra, Deepgram EU,
  or the OpenAI API in one batch. Closing the queue keeps the work running. OpenBean saves new transcripts and keeps
  replacements for review. After a restart, it can reuse completed sections. If the provider stops responding,
  OpenBean retries once. Deepgram receives the whole file again. Other providers receive the unfinished section.
  Both attempts may incur charges.
- **Claude Code and Codex for summaries and the diary.** OpenBean runs `claude -p` or `codex exec` headless for
  each request through your login shell. The CLI gets no tool that runs commands, reads files or goes online.
- **Agent actions over MCP**, off by default. The MCP tools `save_summary` and `sync_recorder` let an agent write
  summaries and start a sync. `list_recordings` gains `needs_summary`.
- **Agent over MCP (advanced)** as a summary and diary choice. An agent serves OpenBean's LLM requests through
  `next_llm_request` and `answer_llm_request`, and the `write_heart_diary` prompt describes the procedure.
- `day_overview` says when a day was too short for a diary.
- **Progress for each recording.** On the Mac, the library shows which recordings are waiting to download.
  The row and detail show the percentage downloaded over Bluetooth or Wi‑Fi and the estimated time left over Bluetooth.
  After an interruption, you can see how much is saved and resume a long download over either connection.

### Changed

- SenseVoice detects the spoken language instead of using Chinese as its language hint.
- Logged Heart mode dictation is excluded from summaries and the diary when a transcript comes from the cloud.
- Every setting is on one Settings page with five groups: General, Recorder, Heart mode, Voice typing, and AI &
  agents. The gears on the Heart mode and Voice typing pages open their group.
- While the main window is open, OpenBean shows a Dock icon and has Go and View menus for its shortcuts.
- The window opens on Recordings until Heart mode is on, and new installs skip the Heart mode introduction.
- Labels call the device "the recorder" everywhere and use one name per thing. Error messages say what failed and
  what to do next.
- Release scripts target only `Alioun/openbean`. The app no longer trusts upstream's signing key.
  Updates stay disabled until a build includes this fork's Sparkle key.
- **Breaking, Swift API:** `CodexAudioTranscriber.transcribe` takes `expectedProvider`. `dictationWindows` and
  `excludedCloudLines` replace `voiceTypingLines(anyOverlap: true)`.

### Fixed

- Recording notes leave out logged Heart mode dictation, as summaries and the diary already did.
- On firmware 03.5x and 03.6x, a file list the recorder refuses with `FF` is an error, so the app no longer drops
  recordings it hasn't downloaded. `bind` refuses to overwrite an existing key file.
- OpenBean asks before it deletes the local copy of a recording that is no longer on the recorder.
- The 16 kHz WAV reader keeps the last frames of a recording.
- A failed diary names the provider that failed, so a disconnected MCP agent points to the agent settings.
- The voice-typing HUD names its stop button and respects Reduce Motion.
- The Mac logs Bluetooth events and the recorder's file list for troubleshooting.
- OpenBean reconnects when a command finds the Bluetooth link gone although macOS never reported a disconnect. Before,
  every file list failed until the app restarted, and recordings went missing from the app.
- After the Mac sleeps or the Bluetooth link drops, a download continues from the frames it already saved. When the
  recorder first answers busy, the Mac keeps `download.part` instead of deleting it and starting the recording over.
- A download you start yourself continues after an interruption even with automatic sync off, and only for the
  recordings you asked for. Voice typing resumes such a download with the same scope.
- If the recorder stops sending audio without an end packet, OpenBean checks the frame count in the file header.
  If a resumed download's size is ambiguous, OpenBean keeps the partial file and retries. A stale duration in the
  recorder's file list could previously cause OpenBean to save an incomplete recording.
