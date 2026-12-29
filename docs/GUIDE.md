# OpenBean user guide

Reference for the parts of OpenBean that the [README](../README.md) only mentions.

The [source build](../README.md#build-from-source) creates **OpenBean Dev** by default. In the paths and
shortcuts below, use `~/Library/Application Support/openbean-dev/` instead of `~/Library/Application Support/openbean/`
and `openbean-dev://` instead of `openbean://`. Both builds share the recorder binding at
`~/Library/Application Support/openbean/d3200-auth.json`. Keep that file private.

## The main window

The window opens on Recordings. Once Heart mode is on, it opens on today's Heart mode page instead. While the window
is open, OpenBean shows in the Dock and in the app switcher and has its own menus. When you close it, OpenBean goes back
to being only the bean in the menu bar.

| Shortcut | Does |
|---|---|
| ⌘1 to ⌘4 | Go to Heart mode, Recordings, Voice typing or Recorder |
| ⌘, | Go to Settings |
| ⌘← and ⌘→ | Previous and next day on the Heart mode page |
| ⌘T | Back to today on the Heart mode page |
| ⌥⌘L | Show or hide the list on the Recordings page |
| ⌃⌘S | Show or hide the sidebar |

The day shortcuts are in the Go menu, and the list and sidebar shortcuts in the View menu.

**Deleting.** *Delete local copy* on a recording that is still on the recorder deletes at once, because the next sync
downloads it again. When the recording is no longer on the recorder, the copy on your Mac is the only one, so OpenBean
asks first and the dialog's default button is Cancel. Notes in the `OpenBean` folder stay, without their link to the
recording. For a recording that is still on the recorder, OpenBean remembers when
its private conversations were, without their words, so they are private again after the next download. It also remembers
where it wrote the recording's note, and updates that note after the next download.

The Recorder page shows the recorder's status, battery, storage and firmware. *Start recording* records on the
recorder without voice typing. Voice-typing files left on the recorder that were never downloaded show up under
Storage as *Delete voice-typing files…*, which lists how many there are before it deletes them.

## Voice typing

1. Wait until the bean icon in the menu bar has no slash — the recorder is connected. (The bean turns solid while
   it listens and shows a small arrow while syncing.)
2. Put the cursor where you want to type.
3. **Press the recorder's button**, wait until the bar at the bottom of the screen changes from "Getting ready…" to
   a pulsing microphone, and speak.
   (The first ~1 s after pressing is not captured.)
4. Press the button again to finish. The keyboard shortcut and *Start voice typing* in the menu do the same.

Pauses decide punctuation and layout (all adjustable in Settings):

| Pause between phrases | Result |
|---|---|
| 0.8 s | Phrase is finalised by SenseVoice |
| up to +0.3 s more | joined with a comma |
| longer | full stop |
| over 2.5 s | full stop and a new paragraph (typed as Shift+Return, so chat apps don't send) |

## LLM service (clean-up, summaries, diary)

Run any OpenAI-compatible server, for example llama.cpp:

```bash
llama-server -hf unsloth/Qwen3-30B-A3B-Instruct-2507-GGUF:Q4_K_M --port 8092 -c 4096 -ngl 99
```

Then enter its address and model name in Settings → AI & agents → *LLM server* (Ollama and LM Studio work too), and
turn on *Clean up each sentence with an LLM* in Settings → Voice typing → *Clean-up*. Smaller models such as Qwen3-4B are faster to download but worse at fixing homophones.

A cloud service works the same way: put its base URL (with or without `/v1`, e.g. `https://api.deepseek.com`), its
model name (e.g. `deepseek-chat`) and an API key in Settings → AI & agents → *LLM server*. The key is kept in your keychain. The text of
each sentence goes to that service. Live voice typing processes audio on your Mac.

The same server writes recording summaries when *Summarise recordings after transcription* is on and *LLM server* is
chosen under *Summaries and diary* (Settings → AI & agents). Summaries skip logged Heart mode dictation.
OpenBean sends the remaining transcript in chunks sized to the server's context length when OpenBean can read it
(llama.cpp's `/props`, or the context length in the server's model list), leaving room for the prompt and the reply,
and in chunks of about 1,800 tokens otherwise; requests have a longer timeout (5 minutes for a local server) and run
in the background. A 4k context (`-c 4096`) is enough; with 8k (`-c 8192`) long recordings need about half as many
requests. With a cloud service the
transcript text leaves your Mac.

## Claude Code or Codex (summaries, diary)

If Claude Code or Codex is set up in your Terminal, OpenBean can use it to write recording summaries, conversation
summaries and the Heart mode diary. Nothing has to stay running. In Settings → AI & agents → *Summaries and diary*,
choose *Claude Code* or *Codex*. The row below the picker says whether OpenBean found the command and whether it is
signed in. A command that isn't installed is marked *(not installed)*. If it isn't signed in, run `claude` or
`codex` once in Terminal and sign in, then click *Check again*.

For each request OpenBean runs the command once, headless, through your login shell, so your `PATH`, shell
functions, aliases and environment apply as in Terminal. The diary is written right after a sync, as with an LLM
server. The call runs in an empty temporary folder and gets the prompt on standard input. Claude Code
runs with `--tools ''`, `--strict-mcp-config` and `--safe-mode`, and Codex runs in its `read-only` sandbox with its
shell, image viewer, sub-agents, plugins, web search and MCP servers turned off. Transcripts can contain anything
that was said, so the model gets no tool that runs a command, reads a file or goes online. The transcripts go to the model provider that Claude Code
or Codex uses, with your account and its usage limits. Clean-up in voice typing keeps using the LLM server.

## Personal word list

Settings → Voice typing → *Edit personal word list…* opens `~/Library/Application Support/openbean/glossary.txt`.
One term per line (names, product names, jargon). Every finalised sentence — voice typing and library transcripts —
is corrected against it without an LLM: Chinese characters that sound the same as a term (toneless pinyin, common
polyphones) are replaced, and English terms get their exact casing and spacing back (`open bean` → `OpenBean`). The
rules are conservative: single characters are never touched, two-character terms only replace one character and only
where it isn't part of another word, and text that already matches stays as it is. Library transcripts are long, so
there same-sound fixes apply only to terms of three or more characters with one character off; write two-character
names as aliases. Replacements are logged. The clean-up step, when on, also prefers these terms.

Transcripts keep the recognizer's original wording of every sentence the word list changed (`raw` in
`transcript.json`), so the list can be re-applied safely: when you save a changed word list (or start OpenBean after
changing it), every existing transcript is recomputed from the original in the background, and notes OpenBean wrote
and you haven't edited are refreshed. Removing a term restores the original wording. `openbean://glossary/apply`
re-applies it by hand. Voice typing history is not changed.

Some words are misheard as something that doesn't sound alike in Chinese — typically English terms inside Mandarin
(`Claude` → `cloud`, `session` → `筛选`). Declare those after an equals sign, separated by commas:

```
Claude Code = cloud code, 克劳德 code
Codex = codeex, code x
session = 筛选
```

Whenever one of the right-hand sides is recognised, the left-hand side is written. English aliases match whole words,
ignoring case, spaces and hyphens (`cloud code`, `cloudcode`, `Cloud-Code`); aliases containing Chinese characters must
match those characters exactly. Lines without `=` work as before, and only the left-hand terms are given to clean-up.
Pick aliases you never say on purpose: a bare `cloud` would turn every real "cloud" into "Claude".

## Recording languages

SenseVoice detects Mandarin, Cantonese, English, Japanese and Korean. For German and English in the same recording,
use Parakeet on your Mac. Both models transcribe speech locally.

1. [Build this fork from source](../README.md#build-from-source). The upstream 0.5.0 download predates this option.
2. Run `Scripts/install-parakeet.sh` in the repository for **OpenBean**, or `Scripts/install-parakeet.sh --dev` for **OpenBean Dev**.
   The script downloads 488 MB and checks the archive before installation.
3. Open **Settings** and select **General** to check the model under **Recordings**.
4. To replace an existing transcript, open a recording with local audio and choose **Transcribe again on this Mac…**.

With Parakeet installed, OpenBean uses it for local recording transcription on Mac, including Heart mode. Voice typing still uses SenseVoice.
To switch back for recordings, move the `parakeet` folder out of the models folder printed by the installer.

The [sherpa-onnx project](https://github.com/k2-fsa/sherpa-onnx) converted
[NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) to 8-bit ONNX.
NVIDIA licenses the weights under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

## Cloud transcription

New recordings use local speech recognition unless you choose Astra on this Mac.
Under **Settings → General → Recordings**, turn on **Transcribe recordings after download**.
Choose **GPT-6.3 Astra via Codex** and confirm the provider. OpenBean queues new downloads for Astra.
OpenBean sends them automatically when it verifies the same account and provider. Without a verified account,
confirm each batch in **Window → Cloud transcription queue** or approve a supported local gateway.

If Codex uses a local gateway at `http://127.0.0.1:<port>/v1`, check the address in the Astra prompt.
Choose **Trust gateway for sync** only if you trust whatever runs at that address. OpenBean checks the provider
and address before each audio section. It cannot detect a change of account or service behind that address.
**Confirm each batch** keeps manual approval. Choose **On this Mac** to stop automatic uploads.

Uploads include the full recording and any dictation captured in Heart mode. Live voice typing stays local.
A recording with a [private conversation](#personal-work-and-private-conversations) is never uploaded automatically.

Astra estimates speaker changes and timestamps. **Speaker A** and **Speaker B** distinguish voices within
one recording. The same letter can mean a different person in another recording. Brackets describe audible
cues such as laughter or a quieter voice. Click a line to hear it. Copying or exporting the transcript
as Markdown includes the labels and cues.

### Transcribe one or more recordings

1. In **Recordings**, select recordings that have audio on this Mac. Command-click to add individual recordings
   or Shift-click to select a range. Choose **Transcribe in the cloud…** from the shortcut menu.
   To include every eligible item in **Not transcribed**, choose **Transcribe all in the cloud…**.
2. Select a provider. Deepgram EU and the OpenAI API each need an API key. You can save or remove the key in Keychain.
   [API billing](https://help.openai.com/en/articles/9039756) is separate from a ChatGPT subscription.
   Astra uses the account and provider configured in your Mac's Codex CLI.
3. Check the recording count, duration, and provider's retention policy. Prices are estimates.
   If a response goes missing, OpenBean retries once. Deepgram receives the whole recording again.
   Other providers receive the unfinished section. The provider may charge for both attempts.
4. Choose **Send** for the selected provider. You can close the window or select another recording while the batch runs.

### Resume a batch or review a replacement

Choose **Window → Cloud transcription queue**. OpenBean keeps completed sections and previews on this Mac.
After a restart, OpenBean checks the account and provider again. For automatic sync jobs, it can also
match the provider and local gateway address you approved in Settings. Manual batches never inherit that approval.
If OpenBean cannot verify a match, choose **Continue…** to confirm the batch again.
**Cancel** stops further uploads for a recording. The provider can still charge for audio it received.

OpenBean saves new transcripts automatically. If a transcript already exists, choose **Review…** to compare
both versions. **Replace transcript** saves the new version. **Discard new transcript…** keeps the original.
Closing the preview leaves both versions available.

Saving applies your personal word list locally and uses your summary and diary settings. Those settings can send
text to a separate service with its own retention policy. OpenBean excludes segments that overlap logged Heart mode
dictation from summaries, the diary and recording notes. Pauses can shift the audio relative to the dictation log, so OpenBean
excludes all possible matches. This can omit nearby speech.

### Providers and retention

All three options request German and English. OpenBean keeps your personal word list and voiceprint out of
the transcription request.

- **Deepgram EU** uses [Nova-3 multilingual](https://developers.deepgram.com/docs/multilingual-code-switching)
  and word timings. OpenBean uses the EU endpoint and sets `mip_opt_out=true` on every request.
  [Deepgram](https://developers.deepgram.com/trust-security/your-data) discards the audio and transcript after
  responding. It retains request and usage metadata.
- **OpenAI API** uses [gpt-transcribe](https://developers.openai.com/api/docs/models/gpt-transcribe) on the global
  API endpoint. OpenBean splits audio near quiet moments on your Mac. The timestamps mark those slices.
  [OpenAI](https://developers.openai.com/api/docs/guides/your-data) lists no abuse monitoring or application state
  retention for `/v1/audio/transcriptions`. Formal Zero Data Retention requires approval and the correct
  [project settings](https://platform.openai.com/settings/organization/data-controls/data-retention).
  OpenBean cannot verify those settings. Check them before sending audio.
- **Codex** uses the [Codex CLI](https://developers.openai.com/codex/auth/) and an audio-capable
  `gpt-6.3-astra` model. Check the CLI account and provider first, including any custom gateway.
  Subscription limits or provider charges apply. OpenBean sends about 90 seconds of audio per temporary session.
  To match voices across sessions, OpenBean can include up to four examples from earlier in the same recording.
  Each example lasts up to four seconds. OpenBean saves these clips with unfinished work and skips logged dictation.
  **API Zero Data Retention does not apply to a Codex subscription.** Turning off
  [model training](https://help.openai.com/en/articles/7730893) still allows data retention.
  OpenBean stops if the CLI cannot transcribe audio. It never switches providers automatically.

## Clean transcripts

Recording transcripts are shown clean by default: filler sounds (呃, 嗯, standalone 啊 / 哦, um, uh), stutters
(我我觉得, 合合合作), words said twice in a row (我也我也, 然后然后) and a sentence-opening 然后， / 就是， / 那个， are hidden,
and the punctuation left behind is tidied. It is plain rules on this device, no LLM: it only removes, never rewrites or
reorders, and keeps anything it is unsure of — reduplicated words (看看, 刚刚, 谢谢, 认认真真), a repeat that spans two
words (中国国家, 现在在哪), numbers, laughter, and "一个一个" or "研究研究". A sentence that is nothing but fillers is
hidden. Switch between *Clean* and *Original* above a transcript, or turn off *Clean up filler words in transcripts*
in Settings (General → Library on the Mac, Transcripts on the iPhone). Copy, Markdown export and notes follow the same setting;
search finds a sentence by either text. The original is what is stored in `transcript.json` and what summaries, the
diary, conversations, Recognise my voice, the word list and the MCP tools use.

## Summaries and notes

- *Summarise recordings after transcription* — after a recording is transcribed, the model chosen under
  *Summaries and diary* in Settings → AI & agents (the LLM server, Claude Code, Codex or Agent over MCP) writes a title (used when you haven't named the recording), a 2–4 sentence summary, key points and action items, in
  the language of the recording. If the service isn't running it is skipped quietly (see the log). Long recordings
  are summarised in parts sized to the server's context (4k when it can't be read), then merged. Voice typing clips are never summarised. *Summarise* /
  *Summarise again* in a recording's toolbar does it by hand.
- *Save a note for each recording to a folder* — pick a folder (for example inside an Obsidian vault) and OpenBean
  writes `<yyyy-MM-dd>-<title>.md` there after each transcription (and summary): YAML frontmatter (`title`,
  `created_at`, `duration`, `source: openbean`, `recording_id`, `tags: [recording]`), the summary, key points, action
  items, an `openbean://open/<id>` link and the transcript with `[mm:ss]` timestamps. Audio is not copied. Text you dictated into
  other apps during a Heart mode recording stays out of the note. Copy and Markdown export still include it. If the name
  is taken the start time is added (`-HHmm`). Summarising again rewrites the same file — unless you have edited it
  since: then OpenBean leaves your edit alone and writes a new file next to it (*Export → Save note to folder* asks
  instead: replace or save as new). *Save notes for existing recordings* back-fills notes for transcribed recordings
  without re-summarising ones that already have a summary.
- *Edit note template…* opens `~/Library/Application Support/openbean/note-template.md` (delete it to go back to the
  default). Placeholders: `{{title}}`, `{{title_yaml}}` (quoted for YAML), `{{date}}`, `{{time}}`, `{{created_at}}`,
  `{{duration}}`, `{{recording_id}}`, `{{summary}}`, `{{key_points}}`, `{{action_items}}`, `{{link}}`,
  `{{transcript}}`, `{{segments}}` (the transcript with one heading per conversation, see below; the same as
  `{{transcript}}` for a recording with one conversation, and what the default template uses);
  `{{#name}}…{{/name}}` keeps the text in between only when `name` isn't empty. Unknown placeholders are left as
  they are.

## Conversations and the daily diary

**Conversations:** after transcription every recording is split into conversations at pauses of two minutes or more
(a conversation longer than 45 minutes is split again, into roughly equal parts at its longest pauses). A recording
with several conversations shows one section per conversation in its transcript and in its note, and on the Heart mode page each
conversation is listed on its own, on the day it started — so a recording left running past 4 AM shows up on both
days. This needs no LLM and is always on. The split is kept next to the recording as `segments.json`.

**Daily diary** (part of Heart mode): each conversation gets a short
summary — a heading, two or three sentences, what was decided, to-dos, the people and things mentioned — and each
day a diary built from them: an overview (one or two sentences for a short day, up to about six for a long one, the
most important thing first), highlights (the day's most noteworthy facts, numbers and ideas, taken from the
conversations' key points), decisions, to-dos and the people mentioned, every item pointing to the conversation it
came from. The model writes the overview, the highlights and the decisions. OpenBean lists the day's to-dos itself.
Decisions and to-dos are only what still matters after the conversation, not how the meeting itself ran. Items whose source can't be found are dropped; so are names that don't appear in the
transcript, pronouns and roles ("I", "the manager", "店长"), and an owner of a to-do unless a real name is given. The
same thing is never listed both as a decision and as a to-do. Lists are kept short (at most 3 decisions per conversation
and 5 per day, up to 8 highlights), and people are listed as spelled, never merged, the ones in most conversations
first. A day with too little said gets no overview, only the list of conversations. The diary appears at the top of the Heart mode page and, with a notes folder, as `<notes folder>/Diary/<yyyy-MM-dd>.md`
with headings in the app's language (the Chinese app uses `日记`), linking to each recording's note. The folder can be
any path relative to the notes folder, as long as it stays inside it or inside the folder one level up (`Diary`,
`../Journal`). Edited diary notes are left alone, as with recording notes.

**To-dos** keep their tick when a recording is transcribed or summarised again, when the word list changes and when
a recording is split differently. When a later conversation brings up an open to-do again, OpenBean adds that
mention to the same to-do, so one tick covers both. A new summary may reword a to-do you haven't ticked, or remove
it when the conversation no longer supports it. Ticked to-dos stay. Conversations of a few sentences get no to-dos.
*To-dos per conversation and day*, under *Summaries and diary* in the settings, limits how many are listed. It
starts at *No limit*. A new limit changes the day's list at once, and conversations and diary notes when they are
written next. Deleting a recording removes its to-dos, except those another recording also mentions. Ticks from
earlier versions are taken over at the first launch. If OpenBean can't read some of its saved files, the to-dos in
question are still listed, with a dot in place of the checkbox, and can't be ticked. It tries again each time it starts.

The diary uses the same LLM service as summaries and makes **several more requests**: one per conversation (more for long
ones) and one or two per day. On our M5 Max with a local Qwen3-30B-A3B a day with a 99-minute meeting took about 25
requests and a minute; with a cloud service the conversation summaries are sent there. With the diary on, a
recording's own summary is put together from its conversation summaries instead of being written separately. Past
days are not rewritten unless something in them changes (a new recording, a new transcription, a changed word
list); the Heart mode page has *Write the diary for this day* for older days. If the service isn't running nothing half-done is
kept and it is tried again later. Data: `<library>/<recording id>/segments.json`,
`<library>/days/<yyyy-MM-dd>/day.json` and one file per to-do in `<library>/todos/`.

## Personal, work and private conversations

Every conversation has a label: *Personal*, *Work* or *Private*. Change it under the title of a recording. In a
recording with several conversations, each one has its own label under its heading. On iPhone the label is also on the
conversation's page.

The model that writes the summary suggests *Personal* or *Work* in the same request. It never suggests *Private*, and it
never replaces a label you chose. A conversation without a label counts as personal. When a recording is split
differently, a new conversation that shares any time with a private one is private too, until you change it. That also
holds when a new transcript has no speech at that time and a later one has it again.
After a new transcript, a conversation within 30 seconds of a private one can become private as well. Voice typing that
close to one always counts as private.

**Private conversations stay on your own devices:**

- Only a model on your own devices or your local network summarises them. With Claude Code, Codex, an agent over MCP or
  a cloud service, OpenBean leaves them out of summaries, the diary and the search for matching to-dos. That
  includes a to-do whose words may come from an earlier summary of the same recording.
- The summary of a conversation that isn't private never gets private to-dos to match, on any model. Otherwise it could
  repeat one as its own.
- Without a local model a private conversation has no summary, and OpenBean says so. *Summarise anyway* sends that one
  conversation to the service set in Settings, for one summary. If the conversation or the chosen model changes before
  it is sent, OpenBean sends nothing and tells you. The day's diary picks up the new summary the next time it is
  written.
- When a cloud model writes the diary, OpenBean adds the lines about private conversations itself, from summaries that
  already exist on this device.
- Automatic cloud transcription skips a recording that holds a private conversation, and the recording is transcribed on
  this Mac. When you send one yourself, OpenBean asks first. An upload covers the whole recording.
- Recording notes leave out the transcript of a private conversation, and diary notes leave out quotes from it.

Marking a conversation private stops requests and uploads that still wait or run, and writes its notes again.
OpenBean doesn't change notes you edited. It lists those that still quote the conversation. Notes that an earlier
version left behind in another folder are not in that list. Text that already went to a cloud service stays there.
OpenBean says so when it knows that it was sent. The label doesn't change *Copy transcript*, *Export transcript as
Markdown…* and *Export audio…*, which always contain the whole recording.

If OpenBean can't read a recording's saved labels, it treats the recording as private for every model outside your
devices.

## Notes for each conversation

On the Mac, OpenBean can write one note per conversation instead of one per recording. This is off until you turn it on
in Settings → General → *Notes for each conversation*. There are two destinations, and both can be on:

- *Write notes to an Obsidian vault* takes the folder you open as a vault in Obsidian. The notes use Obsidian's links.
- *Write notes to a folder of Markdown files* takes any other folder. The notes use standard Markdown links.
  It can lie in the vault, but not in the vault's `OpenBean` folder.

OpenBean creates a folder named `OpenBean` in it and writes only there:

```text
OpenBean/
  Work/2026-12-18 1015 Stadtwerke offer.md
  Personal/2026-12-18 1930 Dinner plans.md
  Diary/2026-12-18.md
  Transcripts/2026-12-18 1015 Stadtwerke offer (transcript).md
  Open to-dos.md
```

The folder names are in the language the app had when you picked the folder. A new title or label renames or moves the
note, and the links in OpenBean's other notes follow. If one of your own notes links to it and the link would break, the
file keeps its name and its place. This includes links through a symbolic link to the note or its
folder, and links in the note itself that come from your template and wouldn't work from the new folder.

**Which recordings:** the ones made after you turn it on. They no longer get a recording note, and their days no longer
get a diary note in the notes folder. *Export → Show note in Finder* takes the place of *Save note to folder* for them.
Older recordings keep their notes. If you already recorded on the day you turn it on, that day still gets its diary note
in the notes folder, and the first new one is about the next day. When an older recording is added to a day that has a new
diary note, that day's diary goes to the notes folder again. When you turn it off, OpenBean finishes the file it is
writing and stops. Recording notes start again, and the new notes stay in the folder.

**Private conversations** get a note in `Personal`, without a transcript. When you mark a conversation private later,
OpenBean removes its transcript note and takes quotes from it out of the diary note. The other conversations lose a title
that they had only from the recording, because it can tell of the private part. OpenBean keeps notes that you edited or
copied. As long as they are in the `OpenBean` folder, Settings lists them, and you can look at them and delete them.
That includes hidden copies and files that OpenBean already found before you removed their properties or section marks.
If the last file OpenBean wrote for a note returns to the same folder under a new name, Settings can still warn about its private speech.
Settings also lists copies of the same edited text in other folders OpenBean writes to.
If a backup or an editor brings back a removed transcript, OpenBean tries again. Settings lists the file if it stays.
OpenBean treats a transcript restored beside the current one as a copy, even if an interrupted rename would use its name.
OpenBean remembers which speech it removed until a run finds that the speech can be shared again.
OpenBean checks existing private-transcript warnings at launch. Settings drops a warning after a scan confirms the file is gone.
If the notes are off or the folder is away, OpenBean does this when it writes there again, even if you deleted the recording
in the meantime. If OpenBean
can't note which notes it has to change, for example because the disk is full, it doesn't change the label and tells
you.

**When you pick a copy** of a folder with these notes, or one from a backup, OpenBean checks that its notes and hidden
work files are downloaded before it saves the destination. On the first run it finishes its own interrupted transcript
removals and puts back an edit caught during the removal if the original name is free.
It moves hidden work files left in a copy into the 30-day store. Settings lists any file OpenBean can't move.
It leaves edited notes in place and lists them in Settings
if they may still quote something private. The same goes for a second file of a note, for example
after a sync conflict. OpenBean rechecks matching copies in other active folders when it learns what a note may quote.
If you bring back older notes in a folder that OpenBean already uses, turn the notes off and on again.
OpenBean then looks at every note there.

To find these notes later, OpenBean remembers when something private was said in a recording you delete. The times are in
`<library>/deleted-private-times.json`, without any text. If OpenBean can't save them, for example because the disk is
full, it keeps the recording and says that it couldn't delete it. You can still delete recordings without a private
conversation. If the file is damaged, OpenBean writes no notes, keeps recordings with a private conversation, and asks
you in Settings to restore the file from a backup.

**What you dictated** into other apps never reaches a note. If OpenBean learns only later that you dictated something, it
takes those lines out again. There is one exception. If you delete a recording while the disk is full or while OpenBean
can't read which parts you dictated, dictated words can stay in notes that it hadn't updated yet. These are notes in a
folder that was away or off, or in a copy that you pick later.

**Your edits are safe.** Once you change a note, OpenBean leaves the file alone and counts it under *Notes you edited*.
A note you delete isn't written again, even if you saved it while OpenBean was replacing it. OpenBean keeps independent
versions of replaced or removed text for 30 days in `<library>/vaults/<destination>/replaced/`. If you save an edit while
OpenBean is removing a transcript, the edited file goes back to its old name if the name is free. OpenBean saves each
later edit it finds as a version of its own. It keeps the displaced file for 30 days after it finds the last one, so an
editor that still has the file open can save to it.

If a library backup still has the displaced text, OpenBean keeps its version for 30 days after it finds
the last edit.

If the store is on a different disk, OpenBean keeps the open file in a private temporary directory on the original
disk and copies later saves into the store. It follows disk renames and waits for an unplugged disk to come back.
If the system removes the temporary file first, the versions already in the store are still there. If OpenBean can't
move the file to a temporary directory outside the vault, it names the file in Settings.

OpenBean keeps a note's name if changing it would break a link in one of your notes. The check includes hidden Markdown
files and skips hidden folders outside `OpenBean/`, such as `.obsidian/`. If OpenBean can't read a file to check for
links, it tries the rename again on the next run.

**When the folder can't be used,** OpenBean writes nothing and says why in Settings and in the sidebar. The folder may
be missing or read-only, or a note in it may not be downloaded from iCloud. OpenBean asks iCloud for all
missing notes at once, including its own hidden files left by earlier writes or removals. OpenBean never creates the folder
you picked again. It keeps a list of what is missing and tries
again when you switch to the app, when something changes or when you press *Try again*. Disks that can't exchange two
files in one step, such as many USB sticks and network drives, can't be used. The folder you pick may be a link, but
`OpenBean` and the folders in it have to be real folders.

**When OpenBean can't read one file,** it leaves the file alone. Any note that could be that file waits for a successful read.
Settings names the file if a note is waiting or there is private or dictated speech to keep out of the folder.
You can try again once the file is readable. A folder with an unreadable note can't be picked yet.

**When OpenBean can't read one of its own recordings,** it can't tell whether you made it private. The notes of that
recording stay as they are until OpenBean can read it, and Settings says so.

**With Heart mode off,** turning this on also writes a summary for each new conversation, with the model chosen in
Settings → AI & agents. The diary stays off.

Your [note template](#summaries-and-notes) also arranges these notes. `{{summary}}`, `{{key_points}}`, `{{action_items}}`
and `{{link}}` work as before. `{{transcript}}` and `{{segments}}` become a link to the transcript note. Other text with a
placeholder, such as `# {{title}}`, stands between markers and stays up to date until you change it in the note. Code that has
such markers of its own is filled in once, and what it shows gets no section in the note. Two markers with nothing between them keep the place for text that comes later, such as the summary. A changed template is for new notes. The
ones you have keep their parts and places. A property such as
`subject: {{title}}` stays up to date too. In a list, a comment beside a placeholder goes away when the placeholder has no
value, or when another line with a comment has the same value. A comment with a placeholder is left out of the properties,
and so is a property whose value spans several lines with `|` or `>`.

## Recognise my voice

Turn on **Recognise my voice** in **Settings → Heart mode** to mark your sentences with a dot. This optional
setting downloads a 28 MB voice model (3D-Speaker CAM++, Apache-2.0). It uses existing audio on your Mac or
iPhone and keeps your voiceprint on the device. [Astra's speaker labels](#cloud-transcription) are separate.
They distinguish voices in one recording without identifying which one is yours.

**How it learns your voice:** clipped to your collar, your voice is the loudest one. In each long Heart mode recording
(15 minutes or more) OpenBean takes the loudest fifth of the speech, groups it by voice and keeps the biggest group as a
guess. When guesses from **two different days** agree, that becomes your voiceprint — settings show *Learning your
voice* until then, and *Ready since …* after. Later recordings whose loudest voice is clearly you nudge it slightly (at most 5%
per recording). A recording whose loudest voice is someone else, because the recorder was probably on a table, gets no
marks and doesn't touch the voiceprint.

**How a sentence is decided:** every sentence is cut into 1.5-second windows; a window counts as you when it is
close enough to your voiceprint (cosine 0.5). A sentence is yours when more than half of its windows are (at exactly
half, when its typical window is). Sentences
shorter than a second are too short to judge: they follow the sentences before and after when both agree, and are
otherwise left unmarked — never counted as someone else. Other speakers are not told apart. In our tests (37
sentences checked by ear) nothing marked as the wearer was wrong and 97% of sentences of 1.5 s or longer were right;
the misses were mostly short replies.

**Earlier recordings:** once it is on, recordings already transcribed are checked in the background, newest first
(this decodes their audio again, about a minute of one CPU core per hour of recording on an M5 Max). Recordings whose audio
was already deleted by Heart mode's retention setting can't be checked and stay unmarked. OpenBean checks new
local transcripts during transcription. After it saves a cloud transcript, it checks the local audio in the background.

**Where things are:** the voiceprint is `voiceprint.json` in the app's data folder
(`~/Library/Application Support/openbean/`, next to — not inside — `Library`), a list of 192 numbers with no audio
and no text; on iPhone it is excluded from iCloud backup. It never goes into notes, exports, the MCP tools, logs or any
network request. Each sentence in `<library>/<recording id>/transcript.json` gets `wearerShare` (the share of its windows
that sound like you), `wearerScore` and `isWearer` (true, false, or absent when undecided). *Forget my voice*
deletes the voiceprint and these marks and turns the setting off; turning the setting off alone keeps them but
stops checking and hides the dots.

**In summaries and the diary:** with the setting on, the conversation summaries in Heart mode are written knowing which
sentences are yours: the model sees every line marked as yours, someone else's or unknown (so another person's "I" is
never read as you), each key point records who said it — checked against the marked lines, and left as unknown rather
than guessed — and to-dos are split into **My to-dos** (you agreed to do it, or were asked to) and **Other people's to-dos**. A
to-do only counts as yours when its wording matches something you said, or the line just before or after; otherwise it
stays as someone else's. The daily diary then writes to you ("you agreed with Wang to…") only for what you said or were
asked to do; what others said is written as theirs ("Wang said…"), and a highlight that puts someone else's words in
your mouth is dropped. Highlights mix what you said with what you were told, each with a small *said by you* /
*said by others* marker. The diary leads with conversations you took part in and puts conversations you only overheard
last. Recordings scanned as *not worn*, still learning, or not
checked yet are summarised exactly as before. Old summaries are **not** redone automatically when marks arrive later
(that would send old transcripts to your model service again): *Summarise again* on a recording, or *Write the diary
for this day*, redoes the conversations of that recording or day whose marks are newer than their summary (or that were
summarised by an older version of this feature).

## Automation, history and logs

**Automation:** `openbean://dictate/toggle` (also `dictate/start`, `dictate/stop`), `openbean://sync` and
`openbean://open` (or `openbean://open/<recording id>`), `openbean://summarize/<recording id>`, `openbean://agent/inbox` (take in the summaries an agent saved: sets the title and writes the note as after the app's own summary; OpenBean also does this when it starts), `openbean://notes/backfill`, `openbean://settings` (or `openbean://settings/<heart|voice|polish|recorder|library|vault|agent|about>`) — for Shortcuts, Raycast or scripts (`open "openbean://dictate/toggle"`).

**Voice typing history:** what you dictate is kept only on this Mac, in
`~/Library/Application Support/openbean/dictation.json`, for the *Voice typing* page and the voice typing line on the Heart mode page.
Turn it off in Settings → Voice typing (*Keep voice typing history on this Mac*) or clear it on the *Voice typing* page.

**Logs:** Settings → General → *Open log*, or `~/Library/Application Support/openbean/openbean.log` — every finalised sentence,
clean-up result and timing, plus connection events.

**Battery log:** the log also records the recorder's battery (`battery event=…` lines: connect / disconnect, every 10%
bucket change of the recorder and the case, going into / out of the charging case, a heartbeat every 10 minutes while
connected, and the length of every voice-typing and record-only session). `python3 -I Scripts/battery-report.py`
turns them into time connected, time off the charger, voice-typing time, drain per hour of standby and per minute of
voice typing, and projected battery life (`--since` / `--until` pick a day; app quits, disconnects, Mac sleep and
charging are left out). The recorder only reports 10% steps, so wear it for a day before trusting the numbers.

## MCP tools

Put the app where you plan to keep it first. In **Settings → AI & agents → For agents (MCP)**, choose
**Copy configuration** to get the absolute path to the bundled server. Merge the server entry into
`mcpServers` in Claude Desktop (Settings → Developer → Edit Config) or Cursor (`~/.cursor/mcp.json`).
OpenBean Dev names the server `openbean-dev`. The release build uses `openbean`.
Restart the client. If you move the app, copy the configuration again.

**Tools:**

| Tool | Arguments | Returns |
|---|---|---|
| `list_recordings` | `from`, `to` (local dates `YYYY-MM-DD`, or `today` / `yesterday`), `query`, `needs_summary` (only recordings with a readable transcript and no summary), `limit` (default 20) | Newest first: id, start time, duration, title, whether it has a transcript and a summary, a one-line gist |
| `get_recording` | `id` | Times, summary, key points, action items, path of its Markdown note, `openbean://open/<id>` link |
| `get_transcript` | `id`, `start_seconds`, `end_seconds`, `conversation`, `max_chars` (default 6000) | Timestamped sentences; a long transcript is cut and the result says where to continue. `conversation` reads one conversation of a long recording |
| `search_recordings` | `query`, `from`, `to`, `limit` (default 10) | Matching recordings with snippets and timestamps. Case-insensitive substring match, so it works for Chinese |
| `day_overview` | `date` (default today) | Every recording of that day with its summary and action items, the conversations of long recordings, and the day's diary first when there is one |
| `save_summary` | `id`, `title`, `summary`, `key_points`, `action_items`, `model` (default `agent: <client name>`), `replace` (default false) | Writes the recording's summary in the app's format and tells a running OpenBean to load it. Refuses a recording without a transcript, and an existing summary unless `replace` is true |
| `sync_recorder` | none | Asks a running OpenBean to sync the recorder. Call `list_recordings` later for the new recordings |
| `write_diary` | `date` (default today) | Asks a running OpenBean to rewrite that day's Heart mode diary, as the button on the day's page does |
| `next_llm_request` | `wait_seconds` (0 to 120, default 60) | Waits for the oldest request OpenBean is waiting on and returns its id, purpose, system and user messages and the JSON Schema of the reply, or says none are pending |
| `answer_llm_request` | `id`, `text`, `model` (default `agent: <client name>`) | Hands the reply to OpenBean. Refuses an unknown, expired or answered id, and text that isn't a JSON object when the request wants one |

`save_summary`, `sync_recorder` and the three diary tools work only after you turn on *Let agents save summaries and start a sync* in
Settings → AI & agents → *For agents (MCP)*. It is off by default. While it is off, all five tools are listed and return an error that
names the setting. The server never starts OpenBean. When OpenBean is not running, `sync_recorder` and `write_diary` do nothing, and
a saved summary shows the next time OpenBean starts. OpenBean then treats the summary like its own: an untitled
recording takes its title, and the Markdown note is written when notes are on.

**Use your agent as the LLM.** Turn on the setting above. Choose **Copy Claude Code command** or
**Copy Codex command** in the same section and run the copied command in Terminal.
Then ask the agent: "summarize my
unsummarized recordings". It finds them with `list_recordings` and `needs_summary`, reads each with `get_transcript`,
and saves each summary with `save_summary`. A sync uses the recording model you chose on this Mac. To summarize
inside the app instead, set a local OpenAI-compatible model in Settings → AI & agents.

**Let an agent over MCP write the Heart mode diary (advanced).** The easy way to have Claude Code or Codex write
the diary is to choose it under *Summaries and diary* (see [Claude Code or Codex](#claude-code-or-codex-summaries-diary)):
OpenBean then runs it by itself. Choose *Agent over MCP (advanced)* instead when another MCP client should be
OpenBean's LLM, or when an agent should run in a loop, for example in a T3 Code workflow. Clean-up in voice typing keeps using the LLM server. OpenBean then sends every request it would
send to its LLM to your agent instead: recording summaries, conversation summaries and the diary. Everything else
stays in the app, such as checking where each diary entry comes from, removing duplicates and writing the day file
and note. The requests wait in `Library/agent-llm/` until the agent answers them with `next_llm_request` and
`answer_llm_request`. OpenBean sends requests only while an agent has called one of these tools in the last two
minutes. Without an agent, it behaves as with an unreachable LLM server: recordings are synced and transcribed, and
the diary is written once an agent is back. A request that gets no answer within 10 minutes is dropped and retried
later.

The server's `write_heart_diary` prompt holds the whole procedure, so any MCP client can run it: sync the recorder,
answer requests while it transcribes, call `write_diary`, answer requests until none are pending, then report the
diary from `day_overview`. In Claude Code, use `/mcp__openbean-dev__write_heart_diary` for OpenBean Dev
or `/mcp__openbean__write_heart_diary` for the release build. A model with a large
context works best. OpenBean sizes its requests for a 128k-token context.

Each result is text for the model plus `structuredContent`; times carry the UTC offset, and every result names the
time zone and today's date. A day runs from 4 AM to 4 AM, as on the app's Heart mode page (Settings → General → "A day
starts at"; or set `OPENBEAN_DAY_START_HOUR`), so a recording made at 1:30 AM belongs to the day before. Recordings still only on the recorder are listed but have no transcript; voice typing
clips are left out.

**Privacy.** The server shares text with the connected agent and its model, which may run in the cloud.
By default, agents can read Heart mode conversation summaries and the diary. Access to the original words
through transcript and search tools requires permission under **Settings → Heart mode**.
For a [private conversation](#personal-work-and-private-conversations) an agent sees only its times and that it is
private, whatever that permission says. The server holds back its title, transcript, summary and to-dos, and any
recording summary or diary that was written with it. `save_summary` refuses a recording that holds nothing but private
conversations. It also refuses one with a conversation that became public after the agent read it, until the agent reads
the transcript again.
The server has no direct access to audio. If you allow agents to start a sync, the app uses your
[recording settings](#cloud-transcription). With automatic Astra transcription on, that sync can send
new recordings to your Codex provider.

`--dev` reads the OpenBean Dev library (the copy inside OpenBean Dev.app does so by default); `--library <path>` or
`OPENBEAN_LIBRARY=<path>` reads any data folder, e.g. a test copy. From source:
`swift build -c release --product openbean-mcp`. It speaks MCP 2026-07-28 (stateless, `server/discover`) and the
`initialize` handshake of 2025-11-25 back to 2024-11-05.
