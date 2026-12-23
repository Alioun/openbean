# Which privacy layers exist, and how does the user route each one?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: [Where do titles, to-dos, people and notes live in OpenBean today?](03-codebase-today.md)
Sources: charting of the note sync map, 2026-12-18

## Question

The summarizer labels each conversation personal or work, and unsure counts as personal. Decide the full set of labels, including private and overheard, how private dictation and conversations marked private are routed with deep customization, what the defaults are, and what a label hides: the note, its diary line, its to-dos, its people and its rollup lines.

[Where do titles, to-dos, people and notes live in OpenBean today?](03-codebase-today.md) found that the transcript section of a recording note still contains logged dictation, which summaries and the diary skip. Decide whether the transcript follows the same rule.

## Resolution

Settled with the user on 2026-12-21.

- **Labels.** Personal, work and private. The summarizer guesses personal or work, and an unsure guess counts as personal. Only the user or a rule sets private. Overheard is a flag from the wearer marks, not a label.
- **Marking private.** A control on each conversation in the app on Mac and iPhone, rules, a `#private` tag in the vault that flows back, and two recorder double taps within 5 seconds. The recorder sends only double-tap marks (`docs/PROTOCOL.md:189`), so a single double tap stays a highlight mark.
- **Precedence.** The latest manual label from the app, the recorder or a vault tag wins, then rules, then the summarizer. Rules never undo a manual label.
- **Defaults.** Private hides only the transcript, and its to-dos stay out of Todoist and Notion, as [How does each task app map lists, labels and to-do ids?](11-task-app-mapping.md) decided. Personal and work notes go to a Personal and a Work folder in one vault, with the label as a note property. The diary holds both and tags each line. Rollups split into a Work and a Personal note, as [What does each rollup hold, and what does it cost to write?](10-rollups.md) decided. Overheard conversations keep their diary line and recording note, but add no to-dos, person or project entries and no rollup lines.
- **Dictation.** Note transcripts drop logged Heart mode dictation, the same rule summaries and the diary follow. This fix ships on its own, before the sync work.
- **Cloud.** A conversation marked private by the recorder or a rule before processing stays on the device for transcription and summaries. A label set later doesn't redo anything already sent.
- **Customizing.** Routing is a matrix of label, content part and destination. The parts are transcript, summary, key points, to-dos, people, place, diary line and rollup lines. Presets in Settings fill the matrix, and the rules file can change any cell.
- **Rule conditions.** Weekday and time of day, keywords, people mentioned, calendar events and place. Keyword and people rules need the transcript, so only time, calendar, place and recorder marks can act before processing.
