# How can OpenBean write Obsidian notes it can read back safely?

Status: resolved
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

## Resolution

Findings: [`research/obsidian-round-trip`](https://github.com/Alioun/openbean/blob/research/obsidian-round-trip/plan/note-sync/research/01-obsidian-round-trip.md), commit `33f67b1`.

- Obsidian documents three anchors OpenBean can write: YAML properties, block ids (`^id`) and comments (`%%`, or `<!-- -->` for other apps). No source says Obsidian keeps them when the user edits around them, so the prototype must test that on a demo vault.
- To-do ids exist only in plugins. Tasks writes `🆔 abc` or `[id:: abc]` and reads one format at a time. Dataview reads a trailing `^id` as `blockId`. Tasks reads a line from its end and stops at the first unknown value, so only a block link or tags may follow its metadata.
- Obsidian counts any character in the brackets as done. A plain Markdown editor knows only `[ ]`, `[x]` and `[X]`.
- Obsidian Sync merges Markdown with diff-match-patch, only while Obsidian runs, and since 1.9.7 may make `(Conflicted copy …)` files instead. iCloud reports conflicts as extra `NSFileVersion` objects with no documented file name.
- No source says what happens when OpenBean writes a note that is open in Obsidian, or whether Obsidian uses file coordination.
- On Mac and iPhone, the user picks the vault folder, OpenBean keeps a security-scoped bookmark and reads and writes through file coordination. `NSFilePresenter` sees only coordinated changes, so OpenBean also needs a scan.
