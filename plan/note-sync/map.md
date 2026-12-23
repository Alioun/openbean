# Wayfinder map: Note sync

Labels: wayfinder:map

## Destination

A build-ready spec for syncing OpenBean's recordings, diary and to-dos into note and task apps in layers, with ticks and edits flowing back. Agents build it slice by slice through poteto-mode, starting with the Obsidian core.

The spec is written: [Note sync spec](spec.md). Every ticket is resolved, and the build starts from its slices.

## Notes

- Domain: the Mac app's note writer (`App/Shared/Notes.swift`, `Sources/OpenBeanVoice/NoteTemplate.swift`, `NoteRules.swift`), the daily diary (`App/Shared/Diary.swift`, `Sources/OpenBeanVoice/DiaryNote.swift`, `DiaryWriter.swift`), conversation summaries with "My to-dos" and "Other people's to-dos" (`ConversationSummarizer.swift`), and `docs/GUIDE.md`, sections "Summaries and notes" and "Conversations and the daily diary".
- Keep what exists: recordings in German and English, Astra's speaker labels and tone cues in notes, the wearer marks that split my to-dos from other people's, and the rule that logged Heart mode dictation never reaches summaries or the diary.
- Skills: grilling tickets call `grilling`, research tickets call `research` or pstack's `how` for this codebase, and the prototype ticket calls `prototype`.
- Safety while planning: no personal recordings, no vault contents, no posts outside this repository and no real sync until the approach is chosen. Prototypes use the app's demo data.
- Charting settled these on 2026-12-18:
  - **Layers.** All four kinds. Depth: day diary, conversation notes, transcript. Privacy: personal and work. Time: week, month and year rollups, each switchable. People and projects: one note each, linked from every conversation that mentions them, with their open to-dos.
  - **Destinations.** Obsidian, a plain Markdown folder, Apple Reminders, Todoist and Notion. Apple Notes was dropped, see Out of scope.
  - **Flow back.** Ticked and reopened to-dos, titles, name corrections into the word list, rewritten summary text, and privacy tags all flow back into OpenBean.
  - **Conflicts.** The vault wins. OpenBean updates only the parts the user never touched, so it writes no second file.
  - **Privacy label.** The conversation summarizer labels each conversation personal or work, and the user can change it. An unsure label counts as personal.
  - **Private content.** Routing of private dictation and conversations marked private is deeply customizable.
  - **Duplicate to-dos.** Each to-do has a stable id. A later mention that matches an open to-do links to it instead of adding a line.
  - **Customizing.** Presets and common switches in Settings, plus a rules file for everything else.
  - **Devices.** The Mac and the iPhone both write and read back.
  - **First slice.** The Obsidian core: depth and privacy layers in Obsidian and plain Markdown, stable to-dos, and ticks flowing back.
  - **Upstream.** Built in the fork. The Markdown layers and to-do ids stay generic and localized in English and Chinese so they can go upstream to imraywang/openbean later. Third-party destinations may stay fork-only.

## Decisions so far

<!-- one line per closed ticket: [title](issues/NN-slug.md): gist -->

- [How can OpenBean write Obsidian notes it can read back safely?](issues/01-obsidian-round-trip.md): properties, block ids and comments are the anchors, and to-do ids need the Tasks or Dataview syntax. Whether Obsidian keeps them through edits is undocumented and goes to the prototype. Detection uses a bookmarked folder, file coordination and a scan.
- [What do Reminders, Todoist, Notion and Apple Notes offer for two-way sync?](issues/02-destination-apis.md): Reminders reads back natively and comes first after the Obsidian core, then Todoist, then Notion through pasted tokens kept in the Keychain. Apple Notes can't flow back.
- [Where do titles, to-dos, people and notes live in OpenBean today?](issues/03-codebase-today.md): only recordings, conversations and days have ids. To-dos, people and projects are plain strings, ticks are keyed by to-do text, and nothing reads a note back. A tick in Obsidian makes today's writer save a second file. The iPhone writes no Markdown, and note transcripts still contain logged dictation.
- [Which privacy layers exist, and how does the user route each one?](issues/06-privacy-model.md): personal, work and private, where only the user or a rule sets private. Private hides the transcript by default, routing is a label, part and destination matrix, and the latest manual label wins. Dictation leaves note transcripts as a fix ahead of the sync.
- [How does a note mark what OpenBean owns and what the user edited?](issues/04-section-markers.md): HTML comments wrap each section, and hashes in the library tell untouched from edited. Edited sections stay, and the app offers newer versions. Edited summaries, titles, name corrections, deletes and folder moves flow back. Diary and rollup prose stays in the vault.
- [What makes a to-do the same to-do across conversations, days and apps?](issues/05-stable-todos.md): a trailing `^ob-…` id, matched by the summarizer against open to-dos of the last 14 days, copied with one id into every note that shows it plus an Open to-dos note. The latest tick wins, rewording flows everywhere, other people's to-dos get a Waiting for list, and caps default to unlimited.
- [How do the Mac and the iPhone share one vault without overwriting each other?](issues/07-two-writers.md): both libraries mirror text into a folder the user picks in iCloud Drive, and audio stays put. The Mac holds the writer lease while awake. iCloud conflicts merge by section, the latest change wins per field, and private transcripts stay out of the mirror by default.
- [What does the vault look like with every layer in place?](issues/08-vault-layout.md): one `OpenBean/` folder with flat Work, Personal, Diary, People, Projects, Reviews and Transcripts folders, transcripts as their own notes, wikilinks in Obsidian and relative links elsewhere. Markers, ids and properties survived Obsidian's editor, rename and property writer. Fingerprints ignore to-do lines and link targets, and the reader parses Obsidian's unquoted YAML as strings.
- [What does each rollup hold, and what does it cost to write?](issues/10-rollups.md): separate Work and Personal notes per week, month and year, read from the period's conversation summaries. A running version updates incrementally each day, and a final one rebuilds after the period ends. Overheard conversations stay out, and a final year costs about 60 local requests.
- [How does each task app map lists, labels and to-do ids?](issues/11-task-app-mapping.md): one adjustable list each for Work, Personal and Waiting for, with the `ob-` id in every item and links to the recording and the note. Tasks added to OpenBean's own lists are adopted, a delete cancels the to-do everywhere, and private to-dos reach only Reminders by default. Two API facts are tested first in their build slices.
- [How do people and projects get their notes, and how do spellings merge?](issues/13-people-projects.md): a person gets a note after two conversations or with an open to-do, and the user confirms suggested projects. Clear spellings merge with an undo, unclear ones ask. Renames and aliases apply everywhere, and only misspellings change transcripts.
- [Where do place and calendar rules get their data?](issues/14-place-calendar.md): the iPhone records entering and leaving places the user names, never a route. Picked calendars feed rules, notes and the summarizer. A private rule that lacks its data holds cloud processing.
- [How do the Mac's and the iPhone's libraries first meet in the mirror?](issues/15-library-merge.md): counts and a backup, then one button. Edited text wins, then the better transcript. Each device writes only its own files, and deleted audio stays recoverable for 30 days.
- [What happens to the notes written before this change?](issues/16-existing-notes.md): untouched notes are rebuilt, edited ones move to an Old notes folder, and untouched twins go. Preview first, undo for 30 days, no LLM requests unless the user asks for labels.
- [What do Settings and the rules file look like?](issues/17-settings-rules-file.md): `rules.yaml` in the mirror folder overrides Settings, which has three presets, the matrix grid and a simple rule builder. The most private label wins, and a broken file leaves the last good rules active.

## Not yet specified

## Out of scope

- [What does Apple Notes get when nothing can flow back from it?](issues/09-apple-notes.md): Apple Notes is dropped for good. Nothing flows back from it, and the other destinations cover notes and to-dos.
- [Can the iPhone's folder picker reach an Obsidian Sync vault?](issues/12-ios-sync-vault.md): Obsidian Sync vaults on the iPhone are dropped, untested. The iPhone writes to iCloud Drive vaults, and the Mac writes for Sync users.
