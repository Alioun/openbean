# What does the vault look like with every layer in place?

Status: claimed
Assignee: agent (this session)
Type: HITL, prototype
Labels: wayfinder:prototype
Part of: [Note sync](../map.md)
Blocked by: [How does a note mark what OpenBean owns and what the user edited?](04-section-markers.md), [What makes a to-do the same to-do across conversations, days and apps?](05-stable-todos.md), [Which privacy layers exist, and how does the user route each one?](06-privacy-model.md)
Sources: charting of the note sync map, 2026-12-18

## Question

Generate a throwaway vault from the app's demo data with the depth, privacy, time, people and project layers, and open it in Obsidian. Decide the folder tree, file names, links between layers, and what each note holds, before the spec fixes them.

Also check on the demo vault whether Obsidian keeps properties, block ids and comments when the user edits around them, which [How can OpenBean write Obsidian notes it can read back safely?](01-obsidian-round-trip.md) found undocumented.

Test the HTML comment markers from [How does a note mark what OpenBean owns and what the user edited?](04-section-markers.md) and the `recording_id` property the same way: edits inside, above and below a section, a moved note and a renamed file.
