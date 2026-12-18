# Where do titles, to-dos, people and notes live in OpenBean today?

Status: resolved
Type: AFK, research
Labels: wayfinder:research
Part of: [Note sync](../map.md)
Blocked by: None
Sources: charting of the note sync map, 2026-12-18

## Question

Use pstack's `how` on this repository to describe, with file and line references:

- Where a recording's title, its conversations, their summaries, key points, decisions, my to-dos, other people's to-dos, people and things are stored, and which of them has an id that survives a re-summary.
- How the note writer and the diary writer decide a file name, detect an edit and write a second file, and what they remember about each written file.
- How the word list feeds transcription and summaries, so a name correction has a place to land.
- What the iPhone app writes, whether it has a notes folder or a diary file, and how its library reaches the Mac's.
- How Heart mode dictation windows and Astra speaker and tone data travel into summaries and notes.

## Resolution

Findings: [`research/codebase-today`](https://github.com/Alioun/openbean/blob/research/codebase-today/plan/note-sync/research/03-codebase-today.md), commit `622158c`. Points the findings mark "inferred" come from reading code, not from running it.

- **Ids.** Only the recording id, the conversation ref `<id>#<index>` and the day key `yyyy-MM-dd` exist. A conversation ref changes when its sentences change: a word-list fix, a re-transcription, an Astra replace or a new cut.
- **Content.** Titles, summaries, key points, decisions, to-dos, people and things are plain strings in `index.json`, `summary.json`, `segments.json` and `days/<date>/day.json`. No to-do, person or project has an id. Ticks are keyed by the exact to-do text in `<id>/todos.json`, so rewording a to-do loses its tick.
- **Note writers.** Files are `<date>-<title>.md` with `-HHmm` or `-2` on a clash, and day notes `<date>.md`. OpenBean remembers only `{path, writtenAt}` per file and never parses a note back.
- **Edit detection.** A note counts as edited when its mtime is over 2 seconds after `writtenAt`. A tick in Obsidian therefore makes the next write a second file and orphans the old one. Notes always write `- [ ]`, so ticks made in the app never reach the vault.
- **Word list.** `glossary.txt` corrects text after transcription. Only the whole-recording summarizer gets its terms in the prompt. A name correction lands as one line there.
- **iPhone.** It shares the writers but has no notes or diary folder and writes no Markdown. Its library does not reach the Mac's.
- **Dictation and Astra.** Summaries and the diary skip logged dictation, but the transcript section of a recording note still contains it. Astra speaker letters and tone cues reach only that transcript and the Mac UI. Wearer marks reach summaries and the diary, not recording notes.
