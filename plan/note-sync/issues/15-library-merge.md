# How do the Mac's and the iPhone's libraries first meet in the mirror?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: None
Sources: Not yet specified on the map, graduated on 2026-12-23

## Question

[How do the Mac and the iPhone share one vault without overwriting each other?](07-two-writers.md) has both devices mirror their libraries into one iCloud Drive folder. Decide what happens on the first merge, what becomes of a recording both devices already hold with different transcripts, summaries or labels, how the mirror's files are laid out and versioned, and what an older app version does with a newer mirror.

## Resolution

Settled with the user on 2026-12-23.

- **First merge.** The app shows how many recordings come from each device and how many are on both. It saves a backup of both libraries' text and starts when the user confirms.
- **Recording on both devices.** Text the user edited wins. Otherwise the better transcript wins as a whole, together with its conversations and summary, because conversation ids follow the transcript. The order is cloud with speakers, then the Mac's, then the iPhone's. Ticks, labels and marks from both are combined. The losing version is kept for 30 days.
- **Deleting later.** A recording deleted on one device disappears from both libraries. Audio on the other device goes to a Recently Deleted list for 30 days and is then removed.
- **File layout.** One folder per recording and one per day. Each device writes only its own files there and reads the other's, so iCloud has no reason to make conflict copies. Reading merges the two by the latest change per field, per [How do the Mac and the iPhone share one vault without overwriting each other?](07-two-writers.md).
- **Versions.** The mirror carries a version number. An older app version reads a newer mirror, doesn't write to it, and asks for an update.
