# What happens to the notes written before this change?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: None
Sources: Not yet specified on the map, graduated on 2026-12-23

## Question

Today's writer leaves notes without section markers or to-do ids, and second files beside notes the user edited. Decide whether old notes move to the layout from [What does the vault look like with every layer in place?](08-vault-layout.md) or stay where they are, how an edited old note keeps its edits, what happens to the second files, whether old to-dos get ids as [What makes a to-do the same to-do across conversations, days and apps?](05-stable-todos.md) describes for ticks, and whether the user previews or can undo the move.

## Resolution

Settled with the user on 2026-12-23.

- **Untouched old notes** are replaced by new ones in the layout from [What does the vault look like with every layer in place?](08-vault-layout.md): one note per conversation instead of one per recording. They are rebuilt from the summaries that exist, without new LLM requests. A recording with no conversation summaries becomes one note from its recording summary.
- **Edited old notes** move unchanged to `OpenBean/Old notes/`, and the new note links to them. "Edited" is today's test, a file modified more than 2 seconds after OpenBean wrote it.
- **Second files.** OpenBean finds pairs by the `recording_id` property. The edited file is kept as an old note, and the untouched twin is replaced by the new note. If both were edited, both are kept.
- **Old diary files** follow the same steps.
- **Ticks** in edited old notes are read once by text and move to the to-do ids from [What makes a to-do the same to-do across conversations, days and apps?](05-stable-todos.md).
- **Labels.** Rules label old conversations right away, and the rest start as personal. A button has the LLM label them, one request per day of recordings, and shows the count first.
- **Dictation.** Rebuilt notes leave logged Heart mode dictation out. The preview flags edited old notes whose recording has logged dictation, since their transcript may still contain it.
- **Preview and undo.** The app lists what will be replaced, moved and kept before anything happens. Replaced files are saved outside the vault for 30 days, and one button restores the old state.
