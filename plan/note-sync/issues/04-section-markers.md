# How does a note mark what OpenBean owns and what the user edited?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: [How can OpenBean write Obsidian notes it can read back safely?](01-obsidian-round-trip.md), [Where do titles, to-dos, people and notes live in OpenBean today?](03-codebase-today.md)
Sources: charting of the note sync map, 2026-12-18

## Question

The vault wins over OpenBean, and OpenBean updates only parts the user never touched. Decide the unit of ownership (note, section, item), how OpenBean marks it in the Markdown, how it tells an edited part from an untouched one, and how a user-edited title, summary or name correction is read back into the library.

## Resolution

Settled with the user on 2026-12-21.

- **Unit.** OpenBean owns each section on its own: summary, key points, decisions, to-dos, transcript and each conversation block. Each to-do line is tracked by its id within the to-do section.
- **Markers.** HTML comments wrap each section, `<!-- openbean:summary -->` to `<!-- /openbean -->`. They stay hidden in Obsidian's Reading view and in most Markdown apps, so the plain Markdown destination uses the same format.
- **Untouched.** OpenBean stores a hash of each section as it wrote it, in its library, and compares before writing. A section without its markers belongs to the user.
- **Newer content.** An edited section stays as the user left it. The app shows that a newer version exists and offers to replace it or compare both.
- **Read back.** An edited summary, key points or decisions section becomes the user's version in the library. A re-summary never replaces it, and the diary and rollups use it.
- **Titles.** A changed `title` property or a renamed file, whichever came last, renames the recording or conversation, and OpenBean keeps the two in step.
- **Names.** A replaced word that looks like a name goes into the word list automatically. The app lists names added this way so the user can undo one.
- **Deletes and moves.** A deleted section or note stays deleted, remembered by its id. A moved note is found again by its `recording_id`, and a move between the Personal and Work folders changes its label.
- **Other notes.** The diary, rollups, person and project notes use the same markers and hashes. Ticks, titles, tags and name corrections flow back from them, and edited prose in them stays in the vault.
- **Scan.** OpenBean watches the vault folder while it runs, scans on launch, and rescans each note right before writing it.
