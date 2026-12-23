# OpenBean, Alioun's fork

**Transcribe German and English in the same soundcore Work (D3200) recording on your Mac.**

OpenBean is an open-source macOS app and local driver for the soundcore Work clip-on recorder. It talks to the
recorder over Bluetooth LE and Wi‑Fi, decrypts its recordings and transcribes them during sync. This fork builds on
[imraywang/openbean](https://github.com/imraywang/openbean), which created the app, the driver and the protocol notes.
This fork adds Parakeet so you can switch languages mid-conversation and keep the audio on your Mac.
If you opt into cloud transcription, GPT-6.3 Astra also estimates speaker changes and marks sounds and shifts in tone.

[中文说明](README.zh-CN.md) · [Build from source](#build-from-source) · [Changelog](CHANGELOG.md) ·
[User guide](docs/GUIDE.md) · [Protocol](docs/PROTOCOL.md) · [Upstream project](https://github.com/imraywang/openbean)

> This fork has no binary release and no automatic updates yet. You install it by building it from source.
> Upstream tests on macOS 26 and 27, Apple silicon and recorder firmware 04.82. The binding path for firmware
> 03.5x and 03.6x was verified on one recorder with firmware 03.68. English and Simplified Chinese UI.

## Why use this fork

- **Your recorder runs firmware 03.5x or 03.6x.** On that firmware the recorder refuses to list or send recordings
  until the Mac proves it holds a binding key. `bin/openbean bind` agrees on a key once, and the app and the
  command-line tool then sign in on every connection.
- **You speak German and English.** SenseVoice now detects the language instead of assuming Chinese. On your Mac,
  the optional Parakeet model transcribes German and English in the same recording.
- **You want to know who said what.** You can opt in to have each new recording transcribed by GPT-6.3 Astra through
  your Codex CLI. The transcript then labels speakers, sounds and changes in tone.
- **You already use Claude Code or Codex.** OpenBean can run either CLI headless for each summary and diary, with no
  server to keep running.
- **You want your agent to do more than read.** With your permission, an agent can save summaries, start a sync and
  write the Heart mode diary over MCP.

![Example Astra transcript with speaker labels, German and English speech, and a laughter cue](docs/images/astra-transcript.png)

## Fork and upstream compared

Upstream here means [imraywang/openbean](https://github.com/imraywang/openbean) at master
[`6f56b89`](https://github.com/imraywang/openbean/commit/6f56b8941c5ea57ce69bd9a1565b020ad2697d5c), the commit this
fork branches from. The comparison covers the Mac app unless stated otherwise.

| | Upstream `6f56b89` | This fork |
|---|---|---|
| Install | Signed and notarized DMG for 0.5.0, automatic updates | Build from source only, no automatic updates |
| Heart mode, voice typing, recordings, iPhone preview | Yes | Same, from upstream |
| Recognise my voice, diary highlights, clean transcripts | Yes, on master after 0.5.0 | Same, from upstream |
| Firmware 04.82 | Yes | Yes |
| Firmware 03.5x and 03.6x | Not supported | Binding-key sign-in from upstream [PR #3](https://github.com/imraywang/openbean/pull/3) by Verky Yi, still open upstream |
| Local transcription language | SenseVoice with Chinese as the language hint | SenseVoice detects the language. Optional Parakeet for German and English |
| Cloud transcription | None. Audio stays on the Mac | Astra for new downloads, plus a queue for one or more recordings with Astra, Deepgram EU or the OpenAI API |
| Speakers | Your own voice, with Recognise my voice | Also Speaker A, Speaker B and audible cues from Astra |
| Summaries and diary | An OpenAI-compatible LLM server | Also Claude Code or Codex headless, or an agent over MCP |
| MCP server | Reads, lists and searches | Also saves summaries, starts a sync and serves the diary's LLM requests, when you allow it |
| Navigation | Settings on several pages, no Dock icon | One Settings page with five groups, Dock icon and menus while the window is open |

The fork also asks before it deletes the only copy of a recording and says what failed in its error messages. On
firmware 03.5x and 03.6x, a refused file list no longer makes the app drop recordings it hasn't downloaded. See the [changelog](CHANGELOG.md) for details.

## What it does

| | |
|---|---|
| **Heart mode** | Wear the recorder all day. Put it back in its case near your Mac and OpenBean syncs the day, transcribes it, splits it into conversations and writes that day's diary and to-dos |
| **Voice typing** | Press the recorder's button or a keyboard shortcut and speak. The text is typed at your cursor in any app, also while the recorder is recording |
| **Recordings** | Automatic sync over Bluetooth (resumable) or Wi‑Fi, transcripts with click-to-seek, search, highlight marks, summaries, Markdown notes into a folder such as an Obsidian vault |
| **For agents** | An MCP server lets your own agent (Claude Code, Codex, Claude Desktop, Cursor and others) list, read and search your recordings. If you allow it, the agent can also write summaries and start a sync |
| **Device layer** | A Swift library and a command-line tool: scan, device info, list, download, decrypt, live audio, button events, and the key bind for firmware 03.5x and 03.6x |

The app never binds or unbinds the recorder, factory-resets it or updates its firmware. Only the command-line tool
binds, and only a recorder that is not bound, as described in [Firmware 03.5x and 03.6x](#firmware-035x-and-036x).
Heart mode can remove synced recordings after it verifies the local copy. Voice typing can delete its own
files without downloading them. Check the warning before deleting leftover voice-typing files.

## Build from source

You need macOS 26 or later on Apple silicon, Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
The setup assistant downloads about 240 MB of speech models. Parakeet adds a 488 MB download.

```bash
git clone https://github.com/Alioun/openbean.git && cd openbean
bin/build-app && open ".build/OpenBean Dev.app"
```

On a fresh checkout the build fetches sherpa-onnx and models for the release app. OpenBean Dev downloads its
own models during setup. Grant **Bluetooth** access to connect the recorder and **Accessibility** to type into
other apps. To update, quit the app, pull `master` and run `bin/build-app` again. See [local signing](docs/DEVELOPMENT.md)
to keep permissions between builds.

`bin/build-app` builds **OpenBean Dev**, a separate app from upstream's released OpenBean:

- Its data is in `~/Library/Application Support/openbean-dev`, so it starts with an empty library.
- macOS asks for its permissions again, because it has its own bundle identifier, `dev.openbean.app.dev`.
- Its bundled MCP configuration uses the name `openbean-dev`. **Settings → AI & agents → For agents (MCP)** shows the command
  for your build.
- To install Parakeet for this build, run `Scripts/install-parakeet.sh --dev`.
- It never checks for updates.

Don't run it next to another OpenBean, because both would connect to the recorder. `OPENBEAN_FLAVOR=release
bin/build-app` builds with the released app's identity and data folder instead. The updater stays disabled until the fork
configures its own signing key.

For the iPhone app, `bin/build-ios` builds for the simulator. It needs no certificate, and the launch argument
`-demo YES` loads sample data. `bin/build-ios device` builds for a phone. First put your own Apple developer team and
a bundle identifier of yours in `App/project.yml` (target `OpenBeanMobile`). The command-line tool, the Swift
library, the demo build and the release process are in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Firmware 03.5x and 03.6x

Firmware 04.82 needs none of this. On 03.5x and 03.6x, bind the recorder to your Mac once:

1. **Back up all recordings before using Unlink.** This erased every recording on the test device. If the recorder
   is still bound to the soundcore app, use **Unlink** there only after checking the backup.
2. Quit OpenBean, run `bin/openbean bind` and press the case button when the tool asks.
3. Start OpenBean. It signs in with the saved key on every connection.

The key is saved in `~/Library/Application Support/openbean/d3200-auth.json`, readable only by you. OpenBean and
OpenBean Dev share it. Binding the recorder to the soundcore app again makes the key invalid.
[Binding-key authentication](docs/PROTOCOL.md#8a-binding-key-authentication-firmware-035x--036x-) has the protocol
details.

## Use

OpenBean lives in the menu bar. Click the bean to open the main window, or right-click it for the menu. While the
window is open, OpenBean also shows in the Dock and has its own menus. The window opens on Recordings, or on today's
Heart mode page once Heart mode is on. The sidebar has these pages:

- **Heart mode.** Off until you finish a short introduction. When on, the page shows today: sync progress, the
  diary, to-dos and the day's conversations. By default, synced recordings are removed from the recorder and local
  audio is kept for 7 days. You can change both, and transcripts are always kept.
- **Recordings.** The list and the selected recording side by side: play, click a sentence to jump there, search,
  summarise, export. OpenBean asks before it deletes the local copy of a recording that is no longer on the
  recorder, because that copy is the only one left.
- **Voice typing.** Everything you dictated. Its gear opens its settings: shortcut (default ⌥ Space), pauses,
  clean-up and the personal word list.
- **Recorder.** Battery, storage and firmware, **Start recording** for meetings and notes, and a button that deletes
  voice-typing files that are still on the recorder and were never downloaded.
- **Settings** (⌘,). Every setting, in five groups: General, Recorder, Heart mode, Voice typing, and AI & agents.

Keyboard shortcuts are in the [user guide](docs/GUIDE.md#the-main-window).

## Transcription

New recordings are transcribed on your Mac unless you choose Astra. Voice typing always runs on your Mac: Apple
dictation shows the live preview and SenseVoice-Small writes the final text.

![The Recordings section of OpenBean's General settings, with the option to transcribe after download and the recording model picker](docs/images/recording-settings.png)

- **On this Mac.** SenseVoice detects Mandarin, Cantonese, English, Japanese and Korean. For German and English in
  one recording, [install Parakeet](docs/GUIDE.md#recording-languages) with `Scripts/install-parakeet.sh --dev` for OpenBean Dev. Once
  installed, Parakeet transcribes every local recording and SenseVoice keeps voice typing. Don't install Parakeet if
  you record in Chinese, Japanese or Korean.
- **GPT-6.3 Astra via Codex, for every new recording.** Off by default. In **Settings → General → Recordings**, turn
  on **Transcribe recordings after download**, choose **GPT-6.3 Astra via Codex** and confirm your Codex provider.
  OpenBean checks the account and provider before automatic uploads. If Codex uses a supported
  [local gateway](docs/GUIDE.md#cloud-transcription), you can trust its address for sync instead.
  OpenBean cannot detect account changes behind that gateway. Choose **On this Mac** to stop automatic uploads.
  Astra estimates speaker changes and timestamps. Speaker labels apply to one recording at a time.
- **Selected recordings.** Select one or more recordings and choose **Transcribe in the cloud…**.
  In **Not transcribed**, choose **Transcribe all in the cloud…** to include all eligible recordings in the list.
  Confirm the batch once. OpenBean saves new transcripts automatically and keeps replacements for review.
  Choose **Window → Cloud transcription queue** to see progress or reopen a preview.

Before you send audio, check these points:

- **Dictation.** Uploads include any dictation the recorder captured in Heart mode. Live voice typing processes audio locally.
  Optional text clean-up sends dictated text to your chosen LLM server. Summaries, the diary and recording notes skip logged Heart mode dictation.
- **Billing.** Astra uses your Codex plan or your provider's prices. Deepgram and the OpenAI API need their own API
  keys. You can save them in Keychain. OpenAI API billing is separate from a ChatGPT subscription.
  If a response goes missing, OpenBean retries once. Deepgram receives the whole recording again.
  Other providers receive the unfinished section. The provider may charge for both attempts.
- **Retention.** OpenAI's API Zero Data Retention does not cover a Codex subscription, so the provider may keep audio
  and text. Deepgram EU discards audio and transcripts after it responds and keeps request metadata.

[Cloud transcription](docs/GUIDE.md#cloud-transcription) in the user guide has every provider's terms and links.

## Summaries, the diary and agents

Summaries and the diary are optional. Choose who writes them under **Settings → AI & agents → Summaries and diary**:

- **An LLM server.** A local OpenAI-compatible server such as llama.cpp, Ollama or LM Studio, or a cloud service.
  The service receives transcript text. If you enable LLM clean-up for voice typing, it uses this server too.
- **Claude Code or Codex.** OpenBean runs `claude -p` or `codex exec` once per request through your login shell. The
  CLI gets no tool that runs commands, reads files or goes online. Transcripts go to that CLI's model provider with
  your account and its usage limits. See [Claude Code or Codex](docs/GUIDE.md#claude-code-or-codex-summaries-diary).
- **Agent over MCP (advanced).** An agent that runs in a loop, such as a T3 Code workflow, serves OpenBean's requests
  through the server's `write_heart_diary` prompt.

`openbean-mcp` ships inside the app. It never goes online, never deletes or records anything, and runs only while an
agent has started it. **Settings → AI & agents → For agents (MCP)** offers a copyable command for your build.

Your agent and its model receive what the server reads. By default, Heart mode shares summaries and the diary
through the read tools. You can enable access to the transcript in Heart mode settings. Turn on **Let agents save summaries and start a sync** to let an agent call `save_summary` and `sync_recorder`.
A sync uses your selected recording model, so with Astra chosen it uploads the new recordings. See
[MCP tools](docs/GUIDE.md#mcp-tools).

## iPhone (preview)

The same recordings library and Heart mode run on an iPhone with iOS 26: Bluetooth sync that continues in the
background, Wi‑Fi transfer for long recordings, on-device transcription, and summaries and the diary from Apple's
on-device model or an LLM service you choose. Voice typing, the MCP server, Parakeet, cloud transcription and Claude
Code or Codex are Mac only. The iPhone and Mac libraries are separate for now.

There is no App Store or TestFlight build. Build it from source as described above. It has been tested on one iPhone
with firmware 04.82. The recorder accepts one connection at a time, so quit OpenBean on the Mac while the iPhone uses
the recorder. To hand the recorder back to the Mac, turn off Bluetooth on the iPhone. Closing the app there may not
release the connection.

## Known limits

- Voice typing misses about the first second after you press the button when the recorder has been idle.
- After voice typing during a recording, OpenBean reconnects Bluetooth (about 5 s) to stop the live stream.
- Bluetooth sync runs at roughly twice real time. For long recordings OpenBean offers Wi‑Fi, which takes your Mac
  offline for about a minute.
- Speakers: with **Recognise my voice** on, OpenBean marks the sentences you (the wearer) said and doesn't tell other
  people apart. Sentences under a second are often left unmarked. Astra's speaker labels are estimates and hold
  within one recording only.
- iPhone: a recording made in the normal mode is treated like a Heart mode recording. Wi‑Fi transfer asks you to
  join the recorder's network each time.

## Credits

[imraywang](https://github.com/imraywang) wrote OpenBean: the app, the iPhone app, the driver, the MCP server and the
protocol notes. Verky Yi worked out the binding-key sign-in for firmware 03.5x and 03.6x in upstream
[PR #3](https://github.com/imraywang/openbean/pull/3). The community notes in
[tacshi/Soundcore](https://github.com/tacshi/Soundcore) were the starting point for the protocol.

## Third-party components

`Scripts/fetch-deps.sh` downloads the speech components. This repository doesn't include them.

- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx): Apache-2.0. ONNX Runtime: MIT.
- [SenseVoice-Small](https://github.com/FunAudioLLM/SenseVoice): the
  [FunASR model license](https://github.com/modelscope/FunASR?tab=readme-ov-file#license).
- [Silero VAD](https://github.com/snakers4/silero-vad): MIT.

`Scripts/install-parakeet.sh` downloads [NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3),
converted to 8-bit ONNX by sherpa-onnx. NVIDIA licenses the weights under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The app includes [Sparkle](https://sparkle-project.org)
for updates.

## Disclaimer

OpenBean is an independent project, not affiliated with, endorsed or sponsored by Anker Innovations. "soundcore" and
"Anker" are trademarks of their owners and are used only to say which hardware this works with. The protocol was
worked out for interoperability with hardware you own. A firmware update may break it at any time.

## License

[Apache-2.0](LICENSE). See [NOTICE](NOTICE).
