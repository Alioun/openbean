# OpenBean

**Use your soundcore Work (D3200) recorder on your Mac without the vendor app or a cloud account.**

OpenBean is an open-source macOS app and local driver for the soundcore Work clip-on recorder. It talks to the
recorder over Bluetooth LE and Wi‑Fi, decrypts its recordings and transcribes them during sync.

[中文说明](README.zh-CN.md) · [Download](https://github.com/imraywang/openbean/releases/latest) · [User guide](docs/GUIDE.md) · [Protocol](docs/PROTOCOL.md)

> Tested on macOS 26/27, Apple silicon, recorder firmware 04.82. English and Simplified Chinese UI.

## What it does

| | |
|---|---|
| **Heart mode** | Wear the recorder all day. Put it back in its case near your Mac and OpenBean syncs the day, transcribes it, splits it into conversations and writes that day's diary and to-dos |
| **Voice typing** | Press the recorder's button (or a keyboard shortcut) and speak; the text is typed at your cursor in any app. Works while the recorder is recording, too |
| **Recordings** | Automatic sync over Bluetooth (resumable) or Wi‑Fi, offline transcripts with click-to-seek, search, highlight marks, summaries, Markdown notes into a folder such as an Obsidian vault |
| **For agents** | An MCP server lets your own agent (Claude Code, Codex, Claude Desktop, Cursor…) list, read and search your recordings, and, if you allow it, write their summaries and start a sync |
| **Device layer** | A Swift library and a command-line tool: scan, device info, list, download, decrypt, live audio, button events |

OpenBean never binds or unbinds the recorder, factory-resets it or updates its firmware. It deletes a recording from
the recorder only when a complete, checked copy is on your Mac, and only when you ask, when Heart mode is set to clean
up after syncing, or for the file a voice-typing session created itself.

## Install

Requirements: macOS 26 or later, Apple silicon. About 240 MB for the speech models.

Download the signed and notarized `OpenBean-<version>.dmg` from
[Releases](https://github.com/imraywang/openbean/releases/latest), open it and drag OpenBean to Applications. A setup
assistant connects the recorder, downloads the speech models and asks for the permissions it needs: **Bluetooth**,
and **Accessibility** to type into other apps. OpenBean updates itself and asks before installing.

## Use

OpenBean lives in the menu bar. Click the bean to open the main window, or right-click it for the menu. While the
window is open, OpenBean also shows in the Dock and has its own menus. The window opens on Recordings, or on today's
Heart mode page once Heart mode is on. The sidebar has these pages:

- **Heart mode.** Off until you finish a short introduction. When on, the page shows today: sync progress, the
  diary, to-dos and the day's conversations. Synced recordings are removed from the recorder and local audio is kept
  for 7 days by default. Both are your choice, and transcripts are always kept.
- **Recordings.** The list and the selected recording side by side: play, click a sentence to jump there, search,
  summarise, export. Deleting the local copy of a recording that is no longer on the recorder asks first, because
  that copy is the only one left.
- **Voice typing.** Everything you dictated. Its gear opens its settings: shortcut (default ⌥ Space), pauses,
  clean-up and the personal word list.
- **Recorder.** Battery, storage and firmware, *Start recording* for meetings and notes, and a button that deletes
  voice-typing files left on the recorder that were never downloaded.
- **Settings** (⌘,). Every setting, in five groups: General (library, notes, speech models, updates), Recorder (sync
  and deleting from the recorder), Heart mode, Voice typing, and AI & agents (summaries, the LLM server, MCP).

Keyboard shortcuts are in the [user guide](docs/GUIDE.md#the-main-window).

Speech recognition runs on your Mac by default. Voice typing uses Apple dictation for the live preview and SenseVoice-Small
for the final text. For summaries, the diary and voice-typing
clean-up, you can choose a local model server such as llama.cpp, Ollama or LM Studio, or a cloud service.
These services receive text. [Cloud transcription](docs/GUIDE.md#cloud-transcription) sends audio when you
enable Astra for new recordings or send a recording manually.

Details — notes and templates, the word list, the diary, automation links, the MCP tools — are in the
[user guide](docs/GUIDE.md).

## On master, not in a release yet

The download is 0.5.0. These are in the source and will be in the next release:

- **German and English recordings.** [Install Parakeet](docs/GUIDE.md#recording-languages) to transcribe both
  languages in one recording on your Mac.
- **Cloud transcription on Mac.** Choose **GPT-6.3 Astra via Codex** in **Settings → General → Recordings**
  to label speakers and show changes in tone on sync. To preview one recording, choose **Transcribe in the cloud…**
  and select Astra, Deepgram EU, or the OpenAI API.
- **The diary is about you.** Turn on *Recognise my voice* (Settings → Heart mode, off by default) and OpenBean
  learns your voice from two days of recordings, marks the sentences you said, and writes the diary around them:
  highlights say who said them, and to-dos are split into yours and other people's. The voiceprint is computed and
  kept on your device and never leaves it.
- **Highlights** in the diary: the facts, numbers and ideas worth keeping from a long day, each linked to its
  conversation.
- **Clean transcripts.** Filler sounds and stutters are removed for reading by fixed rules, on device; the original
  text is kept and one click away.
- **Claude Code or Codex writes the diary.** Choose *Claude Code* or *Codex* for summaries and the diary, and
  OpenBean runs the CLI you already use, headless, for each request. Nothing has to stay running.

## iPhone (preview)

The same recordings library and Heart mode run on an iPhone (iOS 26): Bluetooth sync that continues in the
background, Wi‑Fi transfer for long recordings, on-device transcription, and summaries and the diary from Apple's
on-device model or an LLM service you choose. Voice typing and the MCP server are Mac only, and the iPhone and Mac
libraries are separate for now.

There is no App Store or TestFlight build yet; build it from source (see below). It has been tested on one iPhone
with firmware 04.82. The recorder accepts one connection at a time, so quit OpenBean on the Mac while the iPhone
uses the recorder. To hand it back to the Mac, turn off Bluetooth on the iPhone: closing the app there may not
release the connection.

## For agents (MCP)

`openbean-mcp` ships inside the app. *Settings → AI & agents → For agents (MCP)* shows its path and a ready-to-copy configuration:

```bash
claude mcp add --transport stdio --scope user openbean -- /Applications/OpenBean.app/Contents/Helpers/openbean-mcp
```

It reads only, never goes online and runs only while an agent has started it. What it reads goes to the agent you
connect and the model behind it. Heart mode transcripts are hidden from agents unless you allow them.

**Let Claude Code or Codex write summaries and the diary.** Choose *Claude Code* or *Codex* under *Settings → AI &
agents → Summaries and diary*. OpenBean runs `claude -p` or `codex exec` through your login shell for each request,
without tools that run commands, read files or go online. The transcripts go to that CLI's model provider with your account. This needs no MCP setup.

**Use your agent as the LLM over MCP (advanced).** Turn on *Let agents save summaries and start a sync* in the same section. Your agent can
then write summaries into OpenBean with `save_summary` and ask OpenBean to sync with `sync_recorder`. A sync uses
your selected recording model. Register the server with your agent (Claude Code above, or
`codex mcp add openbean -- /Applications/OpenBean.app/Contents/Helpers/openbean-mcp` for Codex; T3 Code uses the
Claude Code and Codex setup) and ask: "summarize my unsummarized recordings". The in-app option stays: a local
OpenAI-compatible model set in Settings. To have an agent that runs in a loop, such as a T3 Code workflow, write the
Heart mode diary, choose *Agent over MCP (advanced)* under *Summaries and diary* and run the server's
`write_heart_diary` prompt. See [docs/GUIDE.md](docs/GUIDE.md#mcp-tools).

## Build from source

Needs Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
Scripts/fetch-deps.sh          # sherpa-onnx + SenseVoice and VAD models (once)
Scripts/make-signing-cert.sh   # recommended: permissions survive rebuilds
bin/build-app && open ".build/OpenBean Dev.app"
```

For the iPhone app: `bin/build-ios` builds for the simulator (no certificate needed; launch it with `-demo YES` for
sample data), `bin/build-ios device` for a phone. For a phone, first put your own Apple developer team and a bundle
identifier of yours in `App/project.yml` (target `OpenBeanMobile`).

This builds **OpenBean Dev**, a separate app with its own data and permissions; don't run it next to the released
app, both would connect to the recorder. The command-line tool, the Swift library, the demo build and the release
process are described in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md); the wire protocol in
[docs/PROTOCOL.md](docs/PROTOCOL.md).

## Known limits

- Voice typing misses about the first second after you press the button when the recorder has been idle.
- After voice typing during a recording, OpenBean reconnects Bluetooth (about 5 s) to stop the live stream.
- Bluetooth sync runs at roughly twice real time; for long recordings OpenBean offers Wi‑Fi, which takes your Mac
  offline for about a minute.
- Speakers: with *Recognise my voice* on, OpenBean marks which sentences you (the wearer) said; it does not
  tell other people apart, and sentences under a second are often left unmarked.
- iPhone: a recording made in the normal mode is treated like a Heart mode recording; Wi‑Fi transfer asks you to
  join the recorder's network each time.

## Third-party components

Downloaded by `Scripts/fetch-deps.sh`, not included in this repository:
[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) (Apache-2.0) and ONNX Runtime (MIT),
[SenseVoice-Small](https://github.com/FunAudioLLM/SenseVoice) ([FunASR model license](https://github.com/modelscope/FunASR?tab=readme-ov-file#license)),
[Silero VAD](https://github.com/snakers4/silero-vad) (MIT). Updates use [Sparkle](https://sparkle-project.org).

## Disclaimer

OpenBean is an independent project, not affiliated with, endorsed or sponsored by Anker Innovations. "soundcore" and
"Anker" are trademarks of their owners and are used only to say which hardware this works with. The protocol was
worked out for interoperability with hardware you own. A firmware update may break it at any time.

## License

[Apache-2.0](LICENSE)
