# Note sync spec

OpenBean writes conversations, diaries and to-dos into an Obsidian vault or a plain Markdown folder. It sends to-dos to Apple Reminders, Todoist and Notion. Ticks, titles, edited text and privacy marks flow back.

This document says what to build and in which order. The reasons sit in the tickets that the [map](map.md) links. Where a ticket and this spec differ, the spec wins. [Defaults this spec adds](#defaults-this-spec-adds) lists everything no ticket decided.

Code references were checked on 2026-12-23 at commit `0a7f6a1`.

## Rules that hold in every slice

1. **The vault wins.** OpenBean changes only text it wrote and the user has not touched.
2. **Nothing the user wrote is lost.** Before OpenBean replaces or removes a file, it saves the old bytes outside the vault for 30 days.
3. **Missing is not deleted.** An unreadable folder, an expired bookmark or a file that iCloud has not downloaded stops the sync for that destination and shows an error.
4. **Private content goes only to a local model.** A private conversation's content enters an LLM request only when the backend's `sendsTextOffDevice` is `false`. This covers its own summary, the diary, rollups, to-do matching and calendar details.
5. **Logged Heart mode dictation reaches no note, summary, diary, rollup or task app.**
6. **Existing context stays.** Recordings keep their language, German and English included. Transcript notes keep Astra's speaker letters and tone cues. Wearer marks still split my to-dos from other people's.
7. **Every sync feature is off until the user turns it on.** With all of them off, today's behaviour is unchanged.

## Terms

| Term | Meaning |
|---|---|
| Conversation | One segment of a recording, as `segments.json` stores it today |
| Label | `personal`, `work` or `private`, exactly one per conversation |
| Overheard | A flag from the wearer marks, next to the label |
| Section | The text between `<!-- openbean:key -->` and `<!-- /openbean -->` |
| Destination | Obsidian, plain Markdown, Reminders, Todoist, Notion or the library mirror |
| Part | One column of what a conversation can share: transcript, summary, key points, to-dos, people, place, diary line, rollup lines |
| Library mirror | A text copy of the library in a folder the user picks in iCloud Drive |
| Writer | The one device that currently writes the vault and the task apps |

## Data model

The library stays JSON on disk. New fields are optional, so an existing library opens without a conversion step. Every field that can change in more than one place carries `{ value, at, by }`: the value, the time of the change, and the device or app it came from.

### Conversation

`segments.json` gains these fields per conversation:

- `uid`: a number that never changes. It starts equal to today's index, so existing references `<recording id>#<index>` stay valid. Its written form `<recording id>#<uid>` is the `openbean_id` in notes.
- `label`, with its source: `summarizer`, `rule` with the rule's name, or `manual` with the place it came from.
- `overheard`, `place` and `event`.
- `edits`: the user's version of the title, summary, key points or decisions.

**When a transcript changes,** OpenBean cuts the conversations again and matches new to old by shared time. A new conversation takes over the `uid`, label, edits, to-do links and note of the old one that covers more than half of the shorter of the two. Each old conversation passes on its data once, to the best match. An unmatched new conversation gets the next number that was never used. An old conversation without a match keeps its note, and the app lists it under "Conversations that changed".

**Privacy doesn't follow the best match.** Every new conversation that shares any time with a private one is private, until the user changes it. A new transcript moves sentences by a few seconds, so after one a conversation within 30 seconds of private time counts too, unless its own sentences and their times stayed the same or only the wording of the transcript changed and every sentence kept its time. Voice typing within 30 seconds of private time always counts as private. A split or merged conversation therefore never loses its private label by itself. Private time never shrinks by itself. The part of a private conversation's time that no new private conversation covers stays in `ConversationFile.unheard` with a `uid` and the label, and a later conversation that shares time with it is private. Only the user ends it: a label that isn't private also releases the parts kept under that conversation's `uid`. When the user deletes the local copy of a recording that is still on the recorder, `segments.json` stays with the private times and no text.

Code that stores a conversation reference, such as `Days.swift`, stores the `uid`. `ConversationFile.build` still decides by content hash whether a summary has to be written again.

### To-do

A to-do has one record for its whole life:

- `id`: `ob-` and six random lowercase letters or digits.
- `text` and `due`, each with `{ value, at, by }`.
- `history`: every `status` (`open`, `done` or `cancelled`) with `{ value, at, by }`, oldest first. The last entry is the current status, so nothing stores it twice, and a rollup can tell what was open at the end of a past period.
- `mine` and `owner` (a person id or a plain name).
- `origin`: the conversation where it was said, or the app where the user added it.
- `mentions`: each conversation that lists it, with the time of that conversation and the position in its list. A recording summarized as a whole takes the place of a conversation here and in `origin`. Each also keeps `words`, the times whose words the summaries that listed it knew. Nothing there means that it may come from any time. `isPartial` says that the latest of these summaries, one of the whole recording, didn't know everything. `transcript` says which transcript these times are from, and is empty when they are from several.
- `formerly`: the recordings that no longer list it, or no longer in its words. While one of them holds a private conversation, the to-do counts as private.
- `mayReturn`: the recordings that said it and whose local copy the user deleted while they were still on the recorder. Once one is back and holds a private conversation, the to-do counts as private.
- `fromPrivate`: the user deleted a recording that said it in private. The to-do then stays private, also when the recording comes back from the recorder.
- `deleting`: the recordings whose deletion began and isn't done. OpenBean saves `fromPrivate` with it before it removes the files, so a deletion that stops halfway can be finished without the labels.
- `apps`: per task app, the item's own id, its list and the values last written.

A reader outside the user's devices gets to-dos from these records and never from the lines a summary or a day saved. Nobody can tell which conversation a saved line's words came from, so a to-do without a record is left out.

### Note record

One record per note and destination remembers `openbean_id`, the path, the property values, and the text, status and date of each to-do copy, as OpenBean last wrote or accepted them. It also holds the fingerprint of each section as OpenBean last wrote it. Only a write by OpenBean changes that fingerprint, so an edited section stays the user's across every later scan. Sections and notes the user deleted are remembered too. So is a to-do whose last copy the user took out of the note, which stays out of every section. It also counts the lines with a `#private` tag, which are all the user's.

A to-do copy counts as changed when it differs from the record. A copy that still matches it is old, not a reopened to-do. After a scan takes in a tick, the record holds the ticked state, also when the file needs no write.

### Person and project

Each has an id, a name, aliases marked `misspelling` or `short form`, and a list of names the user split off. A project also has the state `suggested`, `confirmed` or `dismissed`.

## Notes

### Layout

```text
OpenBean/
  Work/2026-12-18 1015 Stadtwerke offer.md
  Personal/2026-12-18 1930 Dinner plans.md
  Diary/2026-12-18.md
  People/Priya Nair.md
  Projects/Stadtwerke offer.md
  Reviews/2026-W51 Work.md
  Transcripts/2026-12-18 1015 Stadtwerke offer (transcript).md
  Open to-dos.md
```

Private conversations go to `Personal/`. For Obsidian the user picks the vault itself, which OpenBean recognizes by its `.obsidian` folder. For plain Markdown the user picks any folder. Both destinations can be on at once.

Names go through `NoteTemplate.sanitize`. When a name is taken, ` 2`, ` 3` and so on follow it. Paths are compared in Unicode NFC, so a German umlaut never looks like a rename.

### A conversation note

```markdown
---
title: Stadtwerke offer
type: conversation
date: 2026-12-18
start: "10:15"
end: "10:42"
label: work
recording_id: 1797586500
conversation: 0
source: openbean
openbean_id: "1797586500#0"
tags:
  - recording
  - work
---

<!-- openbean:links -->
[Open in OpenBean](openbean://open/1797586500) · [[2026-12-18|Diary 2026-12-18]] · [[Priya Nair]]
<!-- /openbean -->

<!-- openbean:summary -->
## Summary

Priya wants the offer before Christmas.
<!-- /openbean -->

<!-- openbean:my_todos -->
## My to-dos

- [ ] Send Priya the offer 📅 2026-12-24 ^ob-7k3f9a
<!-- /openbean -->

<!-- openbean:transcript -->
## Transcript

[[2026-12-18 1015 Stadtwerke offer (transcript)|Full transcript]]
<!-- /openbean -->
```

- The section keys are `links`, `summary`, `key_points`, `decisions`, `my_todos`, `other_todos` and `transcript`. Empty sections are left out.
- Section keys, property names and property values are always English. Headings and folder names follow the app's language. Folder names are fixed when the user sets up the destination.
- Obsidian gets wikilinks. Plain Markdown gets relative links with percent-encoded paths.
- A copy of a to-do in a later conversation ends with "mentioned again" and a link to where it began, placed before the date and the id. The link points to the to-do's own block id there, such as `#^ob-7k3f9a`, which tells it apart from links the user wrote.
- When a private transcript is kept back, the transcript section says so in one sentence.
- A user's own `note-template.md` still arranges the note. Placeholders in the properties keep their plain values. In the body, `{{summary}}`, `{{key_points}}`, `{{action_items}}` and `{{link}}` expand to marked sections, and `{{transcript}}` and `{{segments}}` to the marked link to the transcript note. OpenBean adds the properties it needs when the template lacks them.

### Other notes

| Note | Sections |
|---|---|
| Transcript | Link back, transcript with speakers, tone cues and highlight marks |
| Diary | Overview, highlights, marked moments with their quotes, decisions with label tags, my to-dos, other people's to-dos, people, conversations with label tags |
| Open to-dos | My to-dos, then Waiting for with a heading per person |
| Person | Conversations with label tags, their open to-dos |
| Project | Conversations, open to-dos |
| Review | Overview, decisions, highlights, done in the period, still open at its end, people and projects with counts, links to the level below |

A ticked to-do stays in "Open to-dos" until the first write on the next day, so a wrong tick is easy to undo.

### Fingerprints and markers

- A section's fingerprint is a SHA-256 of its text after three reductions: each to-do line becomes its id, each link becomes the `openbean_id` of its target, and trailing spaces, line endings and blank lines that change nothing on the page are normalized. Two spaces that break a line inside a paragraph count. Ticks, rewording and Obsidian's link updates therefore never count as an edit. The to-do ids and their places stand beside the hash, so a to-do line the user adds or removes doesn't count as an edit of the section either.
- A section never spans another opening marker. A missing closing marker gives only that section to the user.
- A section without markers belongs to the user, and OpenBean doesn't add it again.
- Text outside sections is never changed.
- A to-do's line leaves a section only when the library no longer has the to-do or another section takes it. What the user typed on the line goes along. While OpenBean may not write the new section, because the user edited or deleted it or took the to-do out of it, the line stays at its place in the old one.
- OpenBean writes the word `#private` in its own text as `\#private`, which reads the same on the page and is no tag. A to-do line on which the user typed the tag keeps it.
- The property reader follows YAML 1.2 and reads unquoted values as text, because Obsidian writes `start: 10:15`. A write replaces only OpenBean's own properties and keeps every other line byte for byte.

## Reading back

### When

OpenBean scans a destination on launch, when its folder changes, every 15 minutes while it runs, and reads each note again right before writing it. It reads and writes through file coordination and a security-scoped bookmark. The scanner skips `.obsidian`, `.trash` and every other hidden folder.

### What a change means

| The user does this | OpenBean does this |
|---|---|
| Ticks or reopens a to-do copy | Changes the to-do everywhere. The latest change wins. |
| Writes `- [-]` | Cancels the to-do everywhere |
| Rewords a to-do or changes its date | Updates every copy and app |
| Adds a checkbox line inside a to-do section | Adopts it as a new to-do, mine in `my_todos` and other people's elsewhere |
| Removes a to-do line from a note | Leaves it out of that note. The to-do stays open. |
| Edits a summary, key points or decisions section of a conversation note | Saves it as the user's version. Later diaries and rollups use it. |
| Edits a section of any other note | Leaves the section to the user and saves nothing in the library |
| Changes the `title` property or renames the file | Renames the conversation. The later of the two wins. |
| Replaces a word that looks like a name | Adds the correction to the word list and shows it in a list with an undo |
| Adds a `private` tag, as a property or `#private` in the text | Labels the conversation private, as a manual label |
| Removes the `private` tag OpenBean or the user set | Labels it by the folder it is in |
| Moves a note between `Work/` and `Personal/` | Changes the label. A private note stays private. |
| Moves a note anywhere else | Remembers the new place, found by `openbean_id` |
| Deletes a section or a note | Never writes it again, and the app can restore it. The conversation and its to-dos stay. |

`x` and `X` mean done and `-` means cancelled. Any other character in the brackets counts as open and stays as the user typed it.

When OpenBean has newer text for a section the user edited, the app says so and offers to replace or compare it.

A note counts as deleted only when two scans at least a minute apart both miss it and the rest of the folder is readable. When 10 or more notes, or a whole subfolder, go missing at once, the app asks before it treats them as deleted.

### Writing a note

1. Read the file and take in the user's changes.
2. Build the new text from the library and the untouched sections.
3. Skip the write when nothing changed.
4. Check that the file still has the bytes from step 1. If not, start again, up to three times, then leave it for the next scan.
5. Replace the file in one step that keeps the displaced file, and move that file to the 30-day store.
6. Compare the displaced file with the bytes from step 1. If they differ, Obsidian saved in between. Take in those changes and write again.
7. Store the note record. Step 3 stores it too when a change was taken in.

Before step 5, OpenBean stores the record that the new file will make true. The next scan settles which record fits the file, so a stop between the two never makes OpenBean's own text read as the user's edit.

### Renaming

OpenBean renames a file when its title changes. Obsidian updates links only for renames made inside Obsidian. When one of the user's own notes links to the file, OpenBean therefore keeps the file name and changes only the `title` property.

## Labels and routing

### Who sets the label

The latest manual label wins, from the app, the recorder or the vault. Rules come next, then the summarizer. The summarizer answers `personal` or `work`, and an unsure answer counts as `personal`. It never answers `private`.

### Standard preset

| Part | Personal and work | Private |
|---|---|---|
| Transcript | Vault, plain Markdown, mirror | Nowhere outside its device |
| Summary, key points with decisions | Vault, plain Markdown, mirror | Same |
| To-dos | All destinations | Vault, plain Markdown, Reminders, mirror |
| People with projects, place with calendar event | Vault, plain Markdown, mirror | Same |
| Diary line | Vault, plain Markdown, mirror | Same |
| Rollup lines | Vault and plain Markdown, in the note for the label | Same, in the Personal note with a `private` tag |

An overheard conversation keeps its note and its diary line. It adds no to-dos, people, projects or rollup lines.

**Careful** is Standard with two changes: no transcript is written for any label, and private conversations stay out of the vault, the plain Markdown folder and all task apps. **Minimal** writes only the diary and to-dos.

### When routing changes

OpenBean removes content that is no longer allowed. It deletes an untouched section or note after saving it to the 30-day store, and it asks before removing one the user edited. An item removed from a task app because of routing leaves the to-do open.

Content already sent to a cloud service stays there. The app says so when the user marks such a conversation private.

### Private content and models

- A private conversation is summarized only by a local model. Without one, its note says that no summary was written, and the app offers "Summarize anyway". That permission covers one summary of the unchanged conversation by the model chosen at that moment.
- A diary or rollup written by a cloud model gets no private content. OpenBean adds the private lines itself from the finished local summaries, without a model.
- To-do matching leaves private to-dos out of a cloud request. On any model it also leaves them out of the summary of every other conversation, private ones too, because the user can make that conversation public later. A private conversation on a local model gets its own to-dos only when no other part of its recording is private. The times of the words can't settle it, because a new transcript moves them. The same goes for the to-dos of its summary when a local model merges summaries or writes the diary.
- A summary written without a private conversation's words neither removes nor rewords a to-do that this conversation may have said. This holds until the private conversation has a summary of its own. A to-do that the private conversation lists is never reworded by the summary of another one that lists it too, and keeps its day. The same holds the other way round: the private conversation's summary doesn't reword a to-do that another conversation lists too, and one with another day, owner or name becomes a to-do of its own. So does one that is the wearer's on one side only. The private conversation's own summary replaces its to-dos like any other conversation's, even when a new transcript no longer has some of the words. OpenBean compares the to-do's `words` with the private times to tell, and allows for the 30 seconds by which a new transcript can move them. It allows for nothing when both times come from the same transcript.
- A name corrected in a private note is marked private in the word list. It still corrects text on the device, but no prompt sent off the device contains it. This covers `termsLine` in `Summarizer.swift` and the polisher in `App/OpenBean/Dictation.swift:229`. Only the same correction in a note that isn't private lifts the mark.
- The MCP server never returns, quotes or searches a line of a private transcript, whatever `heartAgentTranscripts` says.

"Local" is the app's existing test, `sendsTextOffDevice == false`. It includes a server on the user's own network and excludes Claude Code, Codex and Agent over MCP. For audio, only the transcribers built into the app count as local.

## Build slices

Each slice is one change that lands with its own tests. Slices 1 to 5 are the Obsidian core. Every slice passes `swift test`, `bin/build-app` and `bin/build-ios`, adds English and Chinese strings through `App/Scripts/update-strings.py`, and updates `docs/GUIDE.md`. Tests use made-up conversations or the demo data, never real recordings.

| Slice | Needs |
|---|---|
| 0. Dictation out of note transcripts | Nothing |
| 1. Stable conversations and to-dos | Nothing |
| 2. Labels | 1 |
| 3. Markdown sections, as a library | Nothing |
| 4. Vault writer | 0, 1, 2, 3 |
| 5. Reading back | 4 |
| 6. Old notes | 5 |
| 7. Reminders | 5 |
| 8. People and projects | 5 |
| 9. Rules and routing | 7, 8 |
| 10. Todoist | 9 |
| 11. Notion | 9 |
| 12. Rollups | 9 |
| 13. Library mirror | 9 |
| 14. iPhone writes notes | 13 |
| 15. Recorder mark, places and calendars | 9, and 13 for places |

Slices 0, 1 and 3 can run side by side. After slice 5, so can 6, 7 and 8.

### 0. Dictation out of note transcripts

A recording note must follow the rule summaries already follow.

- **Code:** `writeNote` passes every line from `library.exportLines` at `App/Shared/Notes.swift:485`. Drop the lines that `ConversationStore.voiceTypingLines` returns, from `{{transcript}}` and from each section of `{{segments}}`.
- **Done when:** a Heart mode recording with a logged dictation window renders without the dictated line, on device and cloud transcripts alike. Highlight marks still sit on the right lines. A recording without dictation renders the same bytes as before.

This is a bug fix for today's notes and goes upstream on its own.

### 1. Stable conversations and to-dos

- **Code:** `Conversations.swift`, `Days.swift`, `ConversationSummarizer.swift`, `DiaryWriter.swift`, `NoteService.setDone` in `App/Shared/Notes.swift:101` and the day ticks in `HeartBackground.swift`.
- **Build:** the `uid` and matching rule, the to-do store, and migration of today's `todos.json` ticks, once. The same text comes first. An item that a merged list or the diary reworded passes its tick to the similar to-do it was copied from. A tick without a match becomes its own ticked to-do. The tick of a day without any conversation stays in its old file. When two different to-dos fit equally well, neither gets the tick.
- **Missing records:** a to-do whose record or old tick can't be read is listed from its summary and can't be ticked. The migration tries it again at the next launch.
- **Summarizer:** the request carries open to-dos from the last 14 days, and ticked ones from the same recording, with their ids. The reply gives an existing id or a new to-do, an owner, and a date only when one was said. Code drops an unknown id and treats the to-do as new. Dates resolve against the conversation's day.
- **Caps:** one setting for to-dos, unlimited by default, replaces `maxTodos` in `ConversationSummarizer.swift:39` and `DiaryWriter.swift:77`. The prompt text follows the setting. Decisions, people and things keep their caps.
- **Diary:** it lists to-dos from their records instead of asking the model to copy them.
- **Done when:** a word-list fix, a new transcription and a new cut each keep the `uid`, ticks and edits of the matching conversation. A second mention of an open to-do adds a mention, not a record. Old ticks survive the first launch. A context too small for all open to-dos drops the oldest first.

### 2. Labels

- **Build:** the label with its source on each conversation, the summarizer's guess in the same request, a control in the app on Mac and iPhone, and the fixed Standard routing as a pure function from label, flag, part and destination to yes or no.
- **Model gate:** every LLM request built from conversations goes through one check that drops private content when the backend sends text off the device. Automatic cloud transcription skips a recording with a private conversation, and a manual one asks first. The hook is `Sources/OpenBeanVoice/CloudQueue.swift`.
- **Today's notes:** the recording note and the diary note follow the Standard routing from this slice on, in every write, refresh and backfill. A recording note leaves out the transcript of its private conversations. The diary leaves out marked quotes from them, which `DiaryNote.swift:117` writes today. When the user marks a conversation private, notes nobody edited are written again, and the app lists edited ones that still hold the transcript.
- **MCP:** drop private lines before any lookup in `Sources/OpenBeanMCP/Tools.swift`. That covers `get_transcript`, `search_recordings` with its neighboring sentences, the `query` of `list_recordings`, and the excerpts in lists and `day_overview`.
- **Done when:** a stub cloud backend receives no word of a private conversation through a summary, diary or to-do matching. A split or merge keeps the private label. A re-summary never replaces a manual label. The tests in `PrivateConversationToolTests.swift` cover a recording that mixes private and other conversations and has no summary.

### 3. Markdown sections, as a library

Pure code in `OpenBeanLibrary` with no app or vault access. This part is meant for upstream, so it names no Obsidian feature that plain Markdown lacks, other than the link style it is given.

- **Build:** render and parse notes, properties, sections and to-do lines, compute fingerprints, and compare a file with its note record to get a list of changes.
- **Done when:** tests cover each row of [What a change means](#what-a-change-means) that a single file can show. They also cover a lost closing marker, block-style YAML with unquoted times, CRLF line endings, emoji, umlauts in both Unicode forms, a transcript that contains marker text, a file with no properties, and today's default template. Rendering a parsed note gives the same bytes.

The [prototype](https://github.com/Alioun/openbean/tree/prototype/vault-layout) has a working reader and six edits made through Obsidian. Use them as test cases, not as code.

### 4. Vault writer

- **Build:** the destination settings with a folder picker and bookmark, the writer for conversation, transcript, diary and "Open to-dos" notes, note records, the 30-day store, and the steps in [Writing a note](#writing-a-note).
- **Settings:** the new layout is a choice beside today's recording notes. Until slice 6 it writes only conversations recorded after the user turns it on. With it on, new recordings get the new notes and today's writer stops for them.
- **Heart mode off:** conversation summaries exist only when the diary is on. Turning on the new layout turns them on too, without the diary.
- **Safety until slice 5:** the writer skips any note whose bytes differ from what it wrote.
- **Done when:** the demo library writes the [layout](#layout) twice and the second run changes no file. A folder that is missing, read-only or not downloaded gives an error and no writes. A file changed between read and write, or during the replacement, loses nothing.

### 5. Reading back

- **Build:** the scanner, every row of [What a change means](#what-a-change-means), "newer version" and "restore" in the app, the list of names added to the word list, and the question for mass deletes.
- **Names:** a replacement counts as a name only when one to three words changed, the new word is capitalized and doesn't start a sentence, and the old one is a known person or sounds similar.
- **Done when:** all six prototype edits give the expected change in a running demo app. Two copies changed in different ways resolve to the later one. A copy that is merely old changes nothing. A tick that is taken in and then reopened reads as reopened. An edited diary overview survives three scans and rebuilds. An unmounted folder deletes nothing.
- **By hand, once:** the user repeats the six edits in Obsidian on a demo vault, including a tick in reading view, before the core is called finished.

### 6. Old notes

- **Build:** a preview that lists what is replaced, moved and kept, then the move, then one button that restores the old state for 30 days.
- **Rules:** a note with a `fingerprint` in its record is edited when its content no longer matches it. An older record has none, and its note is edited when the file changed more than 2 seconds after `writtenAt`. Untouched notes are rebuilt from existing summaries without an LLM request. A recording without conversation summaries becomes one note from its recording summary. Edited ones move unchanged to `OpenBean/Old notes/`, and the new note links to them. Pairs are found by `recording_id`, and diary pairs by `date`. An untouched twin is replaced. Today's writer remembers only the newest file of a pair, so any file without a `writtenAt` counts as edited and is kept.
- **Ticks:** ticks in edited old notes move to to-do records by text, once.
- **Labels:** old conversations start as personal. A button lets the model label them after showing how many requests that takes. Rules apply once slice 9 exists.
- **Dictation:** the preview flags edited old notes whose recording has logged dictation.
- **Done when:** a test folder with an untouched note, an edited one and both kinds of pair migrates as previewed, and undo restores every byte. Edits made after the migration are kept aside during an undo.

### 7. Reminders

- **Check first:** with a throwaway list, see whether the Mac and the iPhone both see one item without duplicates. If not, match items by `ob-` id and keep one.
- **Build:** a common interface for task apps, then the EventKit version. It needs the Calendars entitlement and usage strings.
- **Lists:** one choice each for Work, Personal and Waiting for. Work and Personal start on "OpenBean", which the app creates. Waiting for puts the owner's name in the text.
- **Items:** the text and due date, plus a link to the recording with the conversation's title and time, and a link to the Obsidian note. In Reminders the links and the `ob-` id go in the notes field.
- **Flow back:** ticks, text and dates. An item moved to another list stays there and keeps its label.
- **Adopted tasks:** OpenBean adopts tasks the user adds in lists it created, and ignores them in the user's own lists. An adopted task takes the list's label, or personal when Work and Personal share a list. It shows in the diary of the day it was added, marked with its app.
- **Deletes:** a deleted item cancels the to-do in every note and app, and the app can bring it back. An item that is only missing from an answer isn't deleted. OpenBean asks for it by id first. When a whole list or 10 or more items vanish at once, the app asks the user.
- **Links:** an item's Obsidian link is updated after its note is renamed or moved, and left out when no vault is connected.
- **First sync:** open to-dos of the last 14 days, with a button for the rest.
- **Done when:** a fake store passes the shared task app tests, which cover each rule above and a crash between creating an item and saving its id, which must not create a second item. One run against a throwaway list passes by hand.

### 8. People and projects

- **Build:** person and project records, their notes, links from conversation notes, aliases, and the app's lists of merges to undo, unclear names and suggested projects.
- **Rules:** a person gets a note after two conversations or with an open to-do, or earlier when the user creates one in the app or adds a note to `People/`. Names merge by themselves when they sound alike, or when one is a short form that fits only one person. Otherwise the app asks. The user confirms projects, or adds a note to `Projects/`.
- **Aliases:** renaming a note or editing its `aliases` property applies everywhere, except in sections the user edited. The old name stays as an alias. Adding an alias merges, and removing one splits. The user can switch an alias between misspelling and short form in the app. A misspelling also goes to the word list. A short form only links.
- **Done when:** two people named Jonas are never merged. Undoing a merge gives each person back their own conversations. A renamed person is still found under the old name. Overheard conversations never create a person.

### 9. Rules and routing

- **Build:** `rules.yaml`, the three presets, the routing grid and a simple rule builder in Settings. [What do Settings and the rules file look like?](issues/17-settings-rules-file.md) has a sample file.
- **Place:** the file sits beside the word list, and slice 13 moves it to the mirror. It overrides Settings, which marks such a switch as set by the file and links to the line. The app never writes the file. Rules from the builder are stored in Settings.
- **Conditions here:** weekday and time, keywords and people. Slice 15 adds places and calendars.
- **Effects:** set a label, link a project, change the routing of a part or destination, choose a task list, or skip the conversation. A skipped conversation stays in OpenBean and gets no note, diary line or to-dos.
- **Before processing:** a time rule that sets private is checked before anything is sent. The whole recording is then transcribed on the device and cut into conversations, and only the private ones stay with a local model. The check runs when a cloud job is queued and again right before every upload, including the automatic retries inside `CloudJobRunner.attempt`.
- **Clashes:** the most private label wins, private before personal before work. When routing effects clash, the one that shares less wins. Rule order never matters, and `unless` makes exceptions.
- **Errors:** the last version that worked stays active, and the app shows the line and the problem. With no earlier version, new notes wait.
- **Changes:** a rule applies to new conversations. The app counts older ones it would change and asks.
- **First step:** pick a YAML parser and prove that `10:15` reads as text and that a deeply nested file fails cleanly.
- **Done when:** a test covers every cell of the three presets. A rule that sets `private` by keyword or person takes effect before the diary and other notes are written. A stub cloud service receives no audio or text from a recording that a private time rule covers, also when the rule arrives while the job waits. Each effect has a test.

Keyword and people rules need a transcript. By then a cloud transcriber may have heard the audio, and the rule builder says so.

### 10. Todoist

- **Check first:** with a throwaway account, see whether a completion arrives in the `sync_token` delta as `checked: true`. If not, read `GET /tasks/completed/by_completion_date`.
- **Build:** the shared interface over the Sync API with a pasted token in the Keychain, a label per item, and the `ob-` id in the description. Each command's `uuid` is stored before it is sent, so a retry is safe.
- **Done when:** the shared task app tests pass against a stub server, along with rate limits, an expired `sync_token` and a rejected token. No log line contains the token.

### 11. Notion

- **Build:** the shared interface over one database OpenBean creates, with one row per to-do and properties for status, date, list, label, owner, id and links. The pasted token goes in the Keychain.
- **Read back:** query by `last_edited_time`, with an overlap so that edits in the same minute are not missed.
- **Done when:** the shared task app tests pass against a stub server, along with paging and rate limits. A property the user renamed is found by its id.

### 12. Rollups

- **Build:** week, month and year notes, each with its own switch, separate for Work and Personal. Weeks are ISO weeks.
- **Running version:** after each new diary, an update reads the current version and the conversations added since. It has `status: running`.
- **Final version:** the first run after the period ends rebuilds the note once from all conversation summaries and sets `status: final`. Input too large for one request uses the diary's group-and-merge path at `DiaryWriter.swift:246`.
- **Late changes:** they rewrite finished weeks and months on the next run. The app offers a year's rebuild first.
- **Lists:** to-dos, counts and links come from records, without the model.
- **Done when:** week 53 and a week across New Year land in the right notes. Settings shows the expected number of requests. A stub cloud backend receives no private line.

### 13. Library mirror

- **Build:** a folder the user picks in iCloud Drive, with one folder per recording and one per day. Each device writes only its own files and reads the others. Reading takes the latest change per field.
- **Contents:** transcripts, summaries, conversations, to-dos, marks, labels, dictation times, people, projects, note records and deletions, subject to routing. Audio stays on its device.
- **Private transcripts:** they stay out. The mirror says that one is held back and on which device.
- **First merge:** the app counts recordings per device and on both, backs up both libraries' text and starts when the user confirms. For a recording on both, edited text wins, then the better transcript as a whole: cloud with speakers, then the Mac's, then the iPhone's. Its conversations and summary come with it, never mixed with the other device's. Then the other device's edits, labels and ticks move over by shared time, as after a new transcription. Marks combine. The losing version stays for 30 days.
- **After the merge:** each transcript has a version, and conversation fields merge only between copies of the same version.
- **Deletes:** a recording deleted on one device leaves both libraries. Its audio on the other device goes to Recently Deleted for 30 days.
- **Versions:** the mirror has a version number. An older app reads a newer mirror, doesn't write to it and asks for an update.
- **Done when:** two libraries in one test process reach the same state in any order of file arrival. Two devices that cut one recording differently never attach a label to the wrong conversation. Half-written, missing and undownloaded files change nothing. A delete is never undone by an older file.

### 14. iPhone writes notes

- **Build:** the destination picker on the iPhone for iCloud Drive vaults, the writer lease, and merging of iCloud conflict versions.
- **Lease:** the writer renews a file in the mirror every 2 minutes, valid for 10. The Mac takes it whenever it is awake. The iPhone writes only 5 minutes or more after it lapsed, which allows for clocks that differ. iCloud is slow, so both may still write at times, and the merge below handles that.
- **Task apps:** only the writer changes items.
- **Merge:** compare each section of both versions with the note record. The side that changed wins. When both changed, the user's edit wins and OpenBean's text is offered as a newer version. When the user edited both sides, OpenBean keeps the later edit and puts the other in the 30-day store, and the app says so.
- **Done when:** tests merge every combination of changed and unchanged sections. With both devices writing at once, no user text is lost and no task app item doubles.

An Obsidian Sync vault on the iPhone is out of scope. There the Mac writes.

### 15. Recorder mark, places and calendars

- **Check first:** how many places iOS lets one app monitor, and how late an enter or leave event can arrive.
- **Recorder mark:** two double taps within 5 seconds mark the conversation around them private. The four taps leave no highlight mark. One double tap stays a highlight.
- **Before processing:** marks, places and calendar events join the check from slice 9.
- **Holding back:** when a private rule needs a place or an event that is not known yet, the cloud job waits with a new `Hold` reason in `CloudQueue.swift:110`. The app names the rule and offers "Process anyway". Work on the device continues. Until the question is settled, the mirror and all task apps get nothing from these conversations, and the vault and the plain Markdown folder treat them as private.
- **Places:** the iPhone stores a named place and the times it was entered and left, never a route. It asks for "Always" permission when the user adds the first place. Conversation notes get a `place` property.
- **Calendars:** only the ones the user picks. OpenBean asks for access at the first pick. Rules match the calendar, the event title or an attendee. An event belongs to a conversation when their times overlap, the longest overlap first. Its name goes in the note, and its title and attendees go to the summarizer, unless the conversation is private and the model is not local.
- **Done when:** a stub cloud service receives no audio or text from a recording that has an early private mark or an open question about a private rule. The mirror and the task apps receive nothing while the question is open. A recording with a confirmed mark follows the routing for private. An old queue file still loads.

## Defaults this spec adds

No ticket settled these. Each can change before its slice is built.

**Privacy**

- Private content stays out of every later cloud request, also when the label came later. The tickets settled this only for conversations marked before processing.
- Private transcripts are not readable over MCP.
- After a split or merge, every conversation that overlaps a private one is private.
- Names corrected in private notes stay out of cloud prompts.
- Marking a conversation private removes its transcript note, and an edited one only after a question.
- A server on the user's own network counts as local, as it does in the app today.
- A private note stays private when it is moved to `Work/`.

**To-dos**

- A checkbox line added inside an OpenBean to-do section becomes a to-do.
- A to-do line removed from a note cancels nothing.
- A ticked to-do stays in "Open to-dos" until the next day.
- Ids have six characters, because two devices can create them offline.

**Files**

- Replaced files are kept for 30 days in general, not only during the migration.
- A note must be missing in two scans before it counts as deleted, and 10 or more at once lead to a question.
- OpenBean keeps a file name when the user's own notes link to it.
- Deleting a recording in the app leaves its notes in the vault and removes their `openbean://` link. The delete dialog offers to remove untouched notes too.
- The new layout turns on conversation summaries when Heart mode is off.
- A custom note template keeps working, with the transcript as a link.

**Conversations**

- A conversation keeps its identity when a new cut shares more than half of the shorter one's time.

## Out of scope

- Apple Notes, because nothing flows back from it.
- Obsidian Sync vaults on the iPhone.
- Notion pages for conversations or diaries. Notion gets to-dos only.
- Syncing audio between devices.
- An Obsidian plugin. Ids and dates use syntax that the Tasks and Dataview plugins read, and neither is required.
