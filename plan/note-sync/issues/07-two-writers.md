# How do the Mac and the iPhone share one vault without overwriting each other?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: [How can OpenBean write Obsidian notes it can read back safely?](01-obsidian-round-trip.md), [Where do titles, to-dos, people and notes live in OpenBean today?](03-codebase-today.md)
Sources: charting of the note sync map, 2026-12-18

## Question

Both devices write and read back. Decide how the iPhone reaches the vault, which device writes which notes, how a write on one device reaches the other's library, and what happens when both change the same note or to-do before they sync.

[Where do titles, to-dos, people and notes live in OpenBean today?](03-codebase-today.md) found that the iPhone writes no Markdown and its library never reaches the Mac's. So the decision includes whether the iPhone gets its own library sync, or only reads and ticks what the Mac wrote.

[How does a note mark what OpenBean owns and what the user edited?](04-section-markers.md) keeps a hash per written section and a list of deleted notes and sections in the library. Two writers need to share that record, or each device would treat the other one's writes as user edits.

## Resolution

Settled with the user on 2026-12-21.

- **Shared library.** Each device keeps its library locally and mirrors it, recording by recording, into a folder the user picks in iCloud Drive: transcripts, summaries, conversations, to-dos, marks, labels, dictation times, section hashes and deletions. A picked folder needs no iCloud entitlement, so no paid Apple Developer membership. The project signs with upstream's team today (`App/project.yml:103`).
- **Audio** stays on the device that downloaded it. Playback, re-transcription and voice checks happen there.
- **Writer lease.** The Mac writes the vault whenever it is awake and renews a lease every few minutes. The iPhone writes only when the lease has lapsed. The other device reads, ticks and edits.
- **iPhone vault.** An iCloud Drive vault, picked once with the folder picker. Obsidian Sync vaults on the iPhone were dropped, as [Can the iPhone's folder picker reach an Obsidian Sync vault?](12-ios-sync-vault.md) records, so there the Mac is the only writer.
- **Note conflicts.** OpenBean merges iCloud's conflicting versions section by section against the shared hashes. A section only one side changed takes that side. When both changed it, the user's edit wins and OpenBean's text becomes a newer version offered in the app. Then OpenBean marks the conflict resolved.
- **Private.** The library mirror is one more destination in the privacy routing matrix. By default a private conversation's transcript stays on its device, and its label, summary and to-dos go into the mirror.
- **Library disagreements.** The latest change wins per field, as with to-do ticks.
- **Order.** The library mirror comes before the iPhone writes any note.
