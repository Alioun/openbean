# How does a note mark what OpenBean owns and what the user edited?

Status: claimed
Assignee: agent (this session)
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: [How can OpenBean write Obsidian notes it can read back safely?](01-obsidian-round-trip.md), [Where do titles, to-dos, people and notes live in OpenBean today?](03-codebase-today.md)
Sources: charting of the note sync map, 2026-12-18

## Question

The vault wins over OpenBean, and OpenBean updates only parts the user never touched. Decide the unit of ownership (note, section, item), how OpenBean marks it in the Markdown, how it tells an edited part from an untouched one, and how a user-edited title, summary or name correction is read back into the library.
