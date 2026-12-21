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

## Progress

2026-12-21: the generator `vault_prototype.py` wrote three throwaway vaults with invented content to `~/Documents/OpenBean vault prototype/`. The script stays out of this branch and goes to a prototype branch when the ticket resolves. Picks so far: A's flat folders, B's separate transcript notes, and per-destination links (wikilinks for Obsidian, relative Markdown links for the plain Markdown folder). Vault C combines them. The anchor-survival edits are still to run.
