# How can OpenBean write Obsidian notes it can read back safely?

Status: open
Type: AFK, research
Labels: wayfinder:research
Part of: [Note sync](../map.md)
Blocked by: None
Sources: charting of the note sync map, 2026-12-18

## Question

Find the mechanisms a program outside Obsidian can use to write notes and read the user's changes back without losing them:

- Stable anchors inside a note: frontmatter properties, block ids (`^id`), HTML comments, and whether Obsidian keeps each one when the user edits around it.
- Task syntax that carries an id and a done state, in core Obsidian and in the Tasks and Dataview plugins, and what a plain Markdown editor does to it.
- What happens when OpenBean writes a file the user has open, and when Obsidian Sync or iCloud Drive syncs a file two devices changed. Which conflict files each one makes.
- How a Mac app and an iOS app detect changes in a vault folder: file coordination, security-scoped bookmarks, iCloud ubiquity, polling.

Answer with primary sources and note which facts hold on iOS too.
