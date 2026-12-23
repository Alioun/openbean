# How do people and projects get their notes, and how do spellings merge?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: None
Sources: Not yet specified on the map, graduated on 2026-12-23

## Question

People and projects are plain strings today. Decide when a person or a project gets a note, how two spellings of one name become one note and how the user splits a wrong merge, where a project comes from and who can add or rename one, and which parts of these notes the user edits. The folders and markers are settled in [What does the vault look like with every layer in place?](08-vault-layout.md) and [How does a note mark what OpenBean owns and what the user edited?](04-section-markers.md).

## Resolution

Settled with the user on 2026-12-23.

- **When a person gets a note.** Once the name comes up in two conversations or owns an open to-do. The user can create one earlier in the app or by adding a note to `People/`. Until then the name is plain text. Overheard conversations never count, per [Which privacy layers exist, and how does the user route each one?](06-privacy-model.md).
- **Spellings.** OpenBean merges two names by itself when they sound alike, or when one is the short form and only one person fits. The app lists these merges with an undo. When two people fit, such as two Jonases, the app asks.
- **Projects.** OpenBean suggests names that keep coming up in the summaries' mixed list of things, and the user confirms one as a project in the app. A note added to `Projects/` also makes one. Later mentions link on their own.
- **Renames and aliases.** Renaming a person or project note, or editing its `aliases` property, takes effect everywhere: in later notes and in untouched sections of old ones. The old name stays as an alias. Adding an alias merges, and removing one splits.
- **Transcripts.** Each alias is either a misspelling or a short form, and the user can switch it in the app. A misspelling also goes into the word list and corrects transcripts, which keep the recognizer's text in `raw`. A short form only links to the person, because a word list entry would rewrite every spoken "Jonas" to "Jonas Weber", another Jonas included.
- **What the user edits.** Everything outside the marked sections is the user's. The marked sections follow [How does a note mark what OpenBean owns and what the user edited?](04-section-markers.md).
