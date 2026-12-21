# How do the Mac and the iPhone share one vault without overwriting each other?

Status: claimed
Assignee: agent (this session)
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: [How can OpenBean write Obsidian notes it can read back safely?](01-obsidian-round-trip.md), [Where do titles, to-dos, people and notes live in OpenBean today?](03-codebase-today.md)
Sources: charting of the note sync map, 2026-12-18

## Question

Both devices write and read back. Decide how the iPhone reaches the vault, which device writes which notes, how a write on one device reaches the other's library, and what happens when both change the same note or to-do before they sync.

[Where do titles, to-dos, people and notes live in OpenBean today?](03-codebase-today.md) found that the iPhone writes no Markdown and its library never reaches the Mac's. So the decision includes whether the iPhone gets its own library sync, or only reads and ticks what the Mac wrote.

[How does a note mark what OpenBean owns and what the user edited?](04-section-markers.md) keeps a hash per written section and a list of deleted notes and sections in the library. Two writers need to share that record, or each device would treat the other one's writes as user edits.
