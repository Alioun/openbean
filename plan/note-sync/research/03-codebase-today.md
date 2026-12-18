# Where titles, to-dos, people and notes live in OpenBean today

Ticket: [03-codebase-today](../issues/03-codebase-today.md). Part of [Note sync](../map.md).
Method: code and `docs/GUIDE.md` read at commit `2e49228`. Nothing was run, and no library, recording, transcript or notes folder was opened. Claims marked "inferred" follow from reading the code and were not observed.

## Short answer

- Only two things have a stable id. A recording has its id, the recorder's start time in Unix seconds. A conversation has `<recording id>#<index>`, which survives a re-summary but not a changed transcript.
- Titles, summaries, key points, decisions, to-dos, people and things are plain strings in JSON files. No to-do, person or project has an id, and a tick is keyed by the exact to-do text.
- The note writer remembers one thing per written file: its path and the modification time it saw after writing. It never reads a note back. An edit is "modified more than 2 seconds after we wrote it", so a tick in the vault counts as an edit and the next write makes a second file.
- The word list is applied after transcription and to summary output. It is never sent to the recognizer or to Astra. A name correction lands as one line in `glossary.txt`, and a backfill rewrites transcripts and refreshes unedited notes.
- The iPhone app has the same writers as the Mac, since `App/Shared` builds into both. It has no notes folder setting, so it writes no Markdown note and no diary file. Its library is separate from the Mac's and nothing syncs them.
- Astra speaker letters and tone cues reach the transcript section of a per-recording note on the Mac. They never reach summaries or the diary. Wearer marks reach summaries and the diary, not notes. Logged Heart mode dictation is skipped by summaries and the diary, but not by the note's transcript.

## 1. Where each piece of content lives and which ids survive a re-summary

Files sit under `Application Support/openbean/Library/`, set by `AppPaths.library` (`App/Shared/Support.swift:17`).

| Content | Where | Id that survives a re-summary |
|---|---|---|
| Recording title | `Recording.title` in `index.json` (`App/Shared/Library.swift:20`, saved at `:288`, `rename` at `:300`) | Recording id (`Library.swift:16`) |
| Title that a summary filled in | `StoredSummary.appliedTitle` (`App/Shared/Notes.swift:17`) | None. It is a string compared with the current title |
| Recording summary, key points, action items | `<id>/summary.json`, `StoredSummary` wrapping `RecordingSummary` (`Notes.swift:12-18`, `Sources/OpenBeanVoice/Summarizer.swift:16-28`) | Recording id only. The three lists are `[String]` |
| Conversations | `<id>/segments.json`, `ConversationFile` (`Sources/OpenBeanLibrary/Conversations.swift:13-145`) | `ConversationRef` `<id>#<index>` (`Sources/OpenBeanLibrary/Days.swift:7-38`) |
| Conversation title, summary, key points, decisions, to-dos, people, things | `Conversation.summary`, a `ConversationSummary` (`Conversations.swift:336-415`) | The conversation ref. The items are `[String]` |
| My to-dos and other people's to-dos, per conversation | `ConversationSummary.mine`, indexes into `todos`, wearer items first (`Conversations.swift:347`, `:377-378`, built at `Sources/OpenBeanVoice/ConversationSummarizer.swift:392` and `:408`) | None. An index shifts when a to-do is added |
| Who said each key point | `ConversationSummary.said`, parallel to `keyPoints` (`Conversations.swift:349`) | None. Same index rule |
| Day diary: overview, highlights, decisions, to-dos, people, things | `days/<yyyy-MM-dd>/day.json`, `DayFile.diary` (`Days.swift:46-258`, path at `:129-135`) | The date key. Items are `DiaryItem` (`text`, `owner`, `refs`, `mine`, `Days.swift:261-293`) and `DiaryName` (`name`, `refs`, `:295-311`) |
| Day to-do owner | `DiaryItem.owner`, a name string the model gave and code checked against the conversations' people (`DiaryWriter.swift:621-628`) | None |
| My to-dos vs others, per day | `DiaryItem.mine: Bool?`, `nil` when the day has no wearer labels (`Days.swift:266-267`, `:233-234`) | None |
| Tick state on the Mac | `<id>/todos.json`, `TodoState.done: [String]` (`Notes.swift:20-24`, `:87-110`) | None. Key is recording id plus exact text |
| Tick state on the iPhone Today page | `days/<date>/todos.json`, `DayTodoState.done: [String]` (`Sources/OpenBeanLibrary/HeartBackground.swift:272-287`, `App/Mobile/HeartDaySections.swift:326-331`, `:384-403`) | None. Key is exact text within a day |
| Marked moments | `<id>/marks.json`, copied into `Conversation.marks` and `DayFile.marks` (`Conversations.swift:168`, `Days.swift:72`) | Recording id plus seconds offset |
| Note record | `<id>/note.json` and `days/<date>/note.json`, `NoteRecord{path, writtenAt}` (`Notes.swift:27-30`, `App/Shared/Diary.swift:458-461`) | The recording id or the date |

What survives a re-summary, read from the code:

- The recording id and the day key always survive.
- `<id>#<index>` survives when the conversation's sentences are unchanged. `ConversationFile.build` keeps `kind`, `summary`, `summaryModel`, `summarizedAt` and `wearer` of an old conversation only when `from-to-hash` match (`Conversations.swift:87`, `:98-104`). `ConversationStore.setSummary` writes back only when `index` and `hash` both still match (`App/Shared/Conversations.swift:76-87`).
- `<id>#<index>` does not survive a changed transcript. The hash covers every sentence's text and timestamps (`Conversations.swift:57-65`, per conversation at `:93`), so a word list fix, a re-transcription or an Astra replace drops the summary and forces a new LLM call. The index also renumbers when a cut appears or disappears, and a new `Segmenter.version` or params invalidates the file (`Conversations.swift:38-41`, `App/Shared/Conversations.swift:155-177`).
- A to-do's identity is its text. A re-summary that rewords it loses the tick. `setDone` also prunes the saved ticks to the recording's own `actionItems` (`Notes.swift:106-107`). The Mac Today page ticks conversation-level to-dos through the same call (`App/OpenBean/TodayDiary.swift:19-40`, `App/OpenBean/TodayView.swift:203-212`). Inferred: with the diary on, a recording's `actionItems` come from merging conversation to-dos (`Diary.swift:209-222`), so a conversation to-do that the merge rewords or drops is ticked in memory and then not saved.
- People and things are spelled as the transcript spells them. The conversation step drops a name that is not in the transcript or is a pronoun or role (`ConversationSummarizer.swift:365-371`). The day step collects them by exact string and does not merge spellings (`DiaryWriter.swift:636-651`). No file anywhere holds a person or project across days. Titles of conversations are copied into `DayConversation.title` (`Days.swift:170-218`) and cannot be edited by the user.
- Day to-dos merge by text similarity and union their refs (`DiaryWriter.swift:606-616`). The recording-level summary drops the my/other split, because `Diary.swift:213-214` copies conversation `todos` into `actionItems`.

## 2. File names, edit detection and what the writers remember

### Recording notes (`NoteService.writeNote`, `Notes.swift:433-501`)

- Name: `<yyyy-MM-dd>-<sanitised title>.md`. If taken, `-HHmm` is added, then `-2`, `-3` (`Sources/OpenBeanVoice/NoteTemplate.swift:217-234`). With no title the name is `<yyyy-MM-dd>-<HHmm>.md`. `sanitize` replaces `/\:*?"<>|#^[]{}` and caps the title at 80 characters (`NoteTemplate.swift:205-215`).
- Folder: `Settings.notesFolder`, an absolute path chosen on the Mac (`Notes.swift:175-181`, `:543-555`). The file name has no recording id, but the frontmatter has `recording_id` and `source: openbean` (`NoteTemplate.swift:10-17`).
- Rename: when the note is unedited and the recording now has a title, the file is moved to the new name (`Notes.swift:459-469`). Links to the old name are not touched.
- Edit detection: `NoteRules.edited` is `modified - writtenAt > 2 seconds` (`Sources/OpenBeanVoice/NoteRules.swift:43-45`). `writtenAt` is the modification time read right after OpenBean wrote the file (`Notes.swift:495-498`). The note's content is never read or hashed. Any touch that moves the mtime counts, including a tick in Obsidian, a plugin or a sync client.
- A record is ignored when its folder is not the current notes folder or the file is gone (`Notes.swift:446-448`). Then a fresh name is chosen.
- Second file: mode `.auto` with an edited file sets `target = nil` and picks a new name (`Notes.swift:450-456`, `NoteRules.swift:34-41`). `note.json` then points at the new file and the old one is no longer tracked. Mode `.ask` returns `.edited` for the manual "Save note" dialog (`App/OpenBean/NoteViews.swift:138`). Mode `.refresh` skips an edited file, and `.replace` and `.newFile` are the dialog's two answers.
- Triggers: `afterTranscription` (`Notes.swift:232-242`, `.auto`), a word list backfill through `transcriptChanged` (`:246-255`, `.refresh`), a manual summarise (`:258-269`, `.auto`), an agent summary through `reloadSummary` (`:350-363`, `.auto`) and `backfillNotes` (`:513-531`, `.auto`). Recording notes are off by default in Heart mode (`Sources/OpenBeanLibrary/HeartMode.swift:81`, `:120`).
- Body: the default template (`NoteTemplate.swift:9-43`) has YAML frontmatter, then Summary, Key points, Action items as `- [ ] text` (`:114`), an `openbean://open/<id>` link and the transcript, one `###` heading per conversation (`:142-148`). The user's own template lives at `note-template.md` (`App/Shared/Support.swift:25-36`).

### Diary notes (`DiaryService.writeNote`, `App/Shared/Diary.swift:491-528`)

- Name: `<yyyy-MM-dd>.md`, then `<yyyy-MM-dd>-2.md` and up (`Diary.swift:503-507`). Folder is `<notes folder>/Diary` by default, or the relative path in `Settings.diaryFolder` (`Sources/OpenBeanVoice/DiaryNote.swift:177-196`, `Diary.swift:466-470`).
- Edit detection and second file use the same `NoteRules`, always in `.auto` (`Diary.swift:500`).
- It is rewritten only when `day.json` is rewritten or no record exists (`Diary.swift:366-370`, `:452`). The day's signature covers conversation hashes, summaries, marks and the day start hour (`Diary.swift:360-365`). A tick, a title change or a vault edit does not change it.
- Links to recording notes are computed at write time, and a missing note falls back to `openbean://open/<id>` (`Diary.swift:509-512`). Unedited diary notes keep stale links until the day is rewritten (inferred).
- To-dos are always written as `- [ ]` (`DiaryNote.swift:128`) with owner and conversation time links. My and other people's to-dos are two sections when the day has wearer labels (`DiaryNote.swift:131-137`). People and things are one bullet each, spelled as in the day file (`:138-142`).

### What each writer remembers

- Per recording: `summary.json`, `appliedTitle`, `segments.json` with conversation hashes, `todos.json`, `note.json` (path and mtime), and `llm-retry.json` for backoff (`Diary.swift:34-39`).
- Per day: `day.json` with its signature, `note.json`, and the per-day to-do file on the iPhone.
- Not remembered: the written content, a content hash, which sections the user edited, a vault-side id, or a version of the note layout. No code parses frontmatter or checkboxes from a note.

## 3. How the word list feeds transcription and summaries

- File: `glossary.txt`, one term per line and `term = alias1, alias2` for a misheard form (`App/Shared/Support.swift:22`, `:38-52`, `Sources/OpenBeanVoice/GlossaryCorrector.swift:73-85`). The iPhone edits the same format through `WordListView` (`App/Mobile/WordListView.swift:6-8`, `:195-210`).
- Transcription: the list is not an input to the recognizer or to Astra. `docs/GUIDE.md:168` says so for cloud providers, and the Astra prompt has no terms (`Sources/OpenBeanVoice/AstraTranscript.swift:82-94`). Local transcription corrects each sentence after recognition (`App/Shared/Library.swift:1474-1477`). A cloud draft is corrected before saving (`Sources/OpenBeanVoice/CloudTranscriptDraft.swift:61-63`, `:78-82`). In library transcripts, same-sound fixes apply only to terms of three or more characters, so a two-character name needs an alias (`docs/GUIDE.md:95-98`).
- Reversible: a corrected sentence keeps the recognizer's text in `raw` (`Sources/OpenBeanVoice/TranscriptCorrection.swift:12`, `:67-72`).
- Backfill: `GlossaryBackfill` watches the folder, compares `glossaryHash`, rewrites `transcript.json` and calls `transcriptRewritten` (`App/Shared/GlossaryBackfill.swift:48-110`, `TranscriptCorrection.swift:115-120`). That recomputes conversations, then `NoteService.transcriptChanged` (`Library.swift:356-360`, `Notes.swift:246-255`). Only conversations whose hash changed get a new summary, and only when the diary is on. The recording-level `summary.json` is not redone. Unedited notes are refreshed with `.refresh`, and diary days are recomputed.
- Summaries, three behaviours:
  - The whole-recording `Summarizer` puts up to 60 canonical terms into the prompt, never the aliases (`Summarizer.swift:186-192`, `:368`, `:428`), and corrects the output (`:194-197`). `NoteService.summarizer` hands it the list (`Notes.swift:184-196`).
  - `ConversationSummarizer` keeps the list out of the prompt on purpose, because models copy it into people and things (`ConversationSummarizer.swift:274`). It only corrects the result in `finish` (`:364`, `:366-371`).
  - `DiaryWriter` corrects its output with the list (`DiaryWriter.swift:349`, `:632-634`) and puts no terms in the prompt.
- Voice typing sends only canonical terms to its polisher (`App/OpenBean/Dictation.swift:229-230`, `Polisher.swift:40`).
- Where a name correction lands: a new or changed line in `glossary.txt`. Nothing else is a store of names. A correction made in a note or a summary has no path back today, and a re-summary overwrites a changed summary text.

## 4. The iPhone app

- Writers: `App/project.yml` builds `App/Shared` into both targets, so the iPhone has the same `NoteService`, `DiaryService` and `ConversationStore`. It runs on-device transcription and uses Apple's on-device model or a chosen LLM service (`README.md:86-90`, `App/Mobile/ModelSettings.swift`).
- Writes: `index.json`, `<id>/summary.json`, `segments.json`, `todos.json`, `days/<date>/day.json` and `days/<date>/todos.json`, in its own app container.
- Notes folder: none. `Settings.notesFolder` exists on both platforms (`Support.swift:217`) but only the Mac has a chooser (`Notes.swift:540-556`), and `App/Mobile` has no reference to `notesFolder`, `notesEnabled` or `diaryFolder`. So `writeNote` returns "Choose a notes folder" (`Notes.swift:434`) and `DiaryService.noteFolder` is nil (`Diary.swift:466-470`). No diary file is written.
- What leaves the phone: a share sheet per recording with a Markdown file of title, summary, key points, `- [ ]` to-dos and transcript (`App/Mobile/RecordingDetail.swift:268-280`, `Library.swift:1378-1393`), plus plain text and audio. No folder, no sync.
- Reaching the Mac: it does not. `README.md:88-90` says "the iPhone and Mac libraries are separate for now". The entitlements are only hotspot and Wi-Fi info (`App/Mobile/OpenBeanMobile.entitlements`), and no code uses iCloud, CloudKit or an app group. The recorder serves one connection at a time (`README.md:92-95`).
- Same recording on both: the id is the recorder's clock (`Sources/OpenBeanLibrary/VoiceTyping.swift:11`), so both libraries would use the same id. Inferred: Heart mode deletes a recording from the recorder after sync by default (`HeartMode.swift:82`), so the second device usually cannot fetch it. Conversation indexes would differ anyway, since each device transcribes with its own engine.
- Ticks: the recording page ticks by recording and text, like the Mac (`App/Mobile/SummaryCard.swift:35-38`). The Today page ticks by day and text (`HeartDaySections.swift:326-331`). The Mac has no reader for the per-day file.
- Astra and the voiceprint scan differ. Astra code is `#if os(macOS)` (`Library.swift:1203-1327`), so the iPhone has no speaker letters or tone cues. Wearer labels work on both (`docs/GUIDE.md:257-306`).

## 5. Heart mode dictation windows and Astra data

### Dictation windows

- While the user dictates with the recorder streaming, `Dictation.swift` appends a start and end time to `Library/voice-typing.json` (`App/OpenBean/Dictation.swift:722-742`, `Sources/OpenBeanLibrary/VoiceTyping.swift:5-20`, `:135-147`). Only times are stored, no text.
- Local transcripts: `ConversationStore.voiceTypingLines` maps those times to sentence indexes, with 1.5 seconds of tolerance and a half-overlap rule (`App/Shared/Conversations.swift:64-72`, `VoiceTyping.swift:154-171`). Only recordings from Heart mode are filtered (`:174-176`).
- Astra transcripts: sentences carry `cloudWindow` and `cloudTranscribed`. Any sentence whose slice overlaps a window is excluded, and a damaged log excludes everything (`Conversations.swift:56-70`, `VoiceTyping.swift:77-133`). Dictation windows also cut the audio slices and are never replayed as voice references (`Sources/OpenBeanVoice/CodexAudioTranscriber.swift:30-45`).
- Where the exclusion applies:
  - Whole-recording summary: `runSummary` drops the lines (`Notes.swift:277-280`).
  - Conversation summaries and the diary: `Conversation.spokenLines` drops them (`Conversations.swift:183-187`, used at `Diary.swift:155` and `:389`). The conversation hash also ignores them (`Conversations.swift:93`).
  - Per-recording note: not applied. `writeNote` passes every sentence (`Notes.swift:438`, `:482-487`). `Conversation.lines` still spans them, so the transcript section of a note holds the dictated text. Day notes link to conversations and carry no transcript.

### Astra speaker and tone data

- Astra returns turns with a voice letter and a `sound` cue. They become `TranscriptSegment.speakerLabel` and `.sound` (`AstraTranscript.swift:28-54`, `TranscriptCorrection.swift:17-20`).
- Notes: on the Mac, `writeNote` builds the transcript from `library.exportLines` (`Notes.swift:485`). That gives `Speaker A · [cue] text` through `exportLine` and `annotatedText` (`Library.swift:49-59`, `:335-341`, `TranscriptParagraphs.swift:35-40`). On the iPhone `exportLines` returns the plain lines. The speaker letters are anonymous and per recording, so "Speaker A" can be someone else in the next one (`docs/GUIDE.md:149-152`).
- Summaries and the diary: not used. Every summary path reads `segments[i].text` only (`Notes.swift:278-280`, `Diary.swift:181`, `:389`).
- Wearer marks are separate. The voiceprint scan sets `isWearer` on sentences and `WearerStats` on conversations (`TranscriptCorrection.swift:23-28`, `Conversations.swift:270-333`). The conversation prompt tags lines `[me]`, `[other]` or `[?]` (`ConversationSummarizer.swift:113-124`), and the day prompt groups by speaker (`DiaryWriter.swift:180-222`). Code then checks to-dos and key points against the marked lines (`ConversationSummarizer.swift:374-404`). A summary older than the scan, or written in an older label format, is stale and is redone only by a manual re-summary or "Write the diary for this day" (`Sources/OpenBeanVoice/WearerLabels.swift:18-23`, `Diary.swift:341-349`).
- An Astra replace resets `speakerScan` and starts a new backfill (`Library.swift:1316-1320`), so wearer labels follow later and old summaries are not redone.
- Notes carry no wearer marks. Only the day note shows `said by you` and `said by others` on highlights, and the my and other to-do sections (`DiaryNote.swift:99-105`, `:131-137`).

## Gaps for note sync

What has no stable id:

- Every to-do, in all four places: `actionItems`, `ConversationSummary.todos`, `DiaryItem` and the note checkbox. Identity is text, and `mine` is a list index.
- Key points, decisions, highlights, people, things. People and things are strings per conversation and per day, with no merge, alias or cross-day record.
- A conversation across a transcript change. `<id>#<index>` follows the segmentation, not the content.
- A note section. The vault file has no per-line or per-section marker, so nothing can find "the to-do I ticked" or "the summary I rewrote" after the fact.
- A note file. The only link from file to recording is the path in `note.json` and the `recording_id` frontmatter, which no code reads.

What is not stored:

- Any read of a written note: content, hash, checkbox state, edited sections, frontmatter changes. Edit detection is one mtime comparison.
- A privacy label, personal or work. Nothing in the summarizer, the day file or the notes carries one. Routing of dictation or private conversations has no hook except the Heart mode window filter.
- Owners as people. `DiaryItem.owner` is a string, and a to-do's other assignee is not linked to a person.
- Projects. "Things" is the nearest field and it is a plain string list capped at 5 per conversation and 8 per day.
- Ticks beyond text. Mac and iPhone ticks are recording-scoped and day-scoped files that the diary never reads, and the day note and recording note always write `- [ ]`. A done to-do stays unticked in the vault.
- Provenance of a ticked or reworded item: which summary run produced it, so a re-summary cannot tell "same to-do" from "new to-do".
- Weekly, monthly and yearly layers, depth layers beyond recording and day, and any carry-forward of open to-dos.
- The old second files. A replaced note is untracked, so there is no list of "second files written beside edited notes".
- A layout version. Existing notes cannot be told apart from a future format by anything but their content.
- The sections the user touched. Today an edit freezes the whole file. The map's rule "update only the parts the user never touched" has no data to stand on.

What the iPhone app lacks:

- A notes folder, a notes setting, a diary folder and a note template.
- Any way to write a Markdown file outside the app, except the one-recording share sheet.
- A link to the Mac library. The two libraries have no sync, and a recording can usually live on only one of them.
- Astra speaker letters and tone cues, so its transcripts and notes never have them.
- A reader for the Mac's tick files, and a writer for the iPhone's day-level file on the Mac.

Smaller hazards found on the way:

- The user's rename of a note's file or a tick in Obsidian both move the mtime. The next `.auto` write then creates a second file, and `Notes.swift:456` logs it.
- A Heart mode user has recording notes off by default, so the transcript section of a note is rare. If a transcript layer is added, the dictation windows need to filter it, as the summary paths already do.
- Recording-level notes show merged to-dos without the my and other split, while day notes show the split. A sync that reads only recording notes loses it.
