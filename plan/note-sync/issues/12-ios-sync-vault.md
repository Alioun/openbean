# Can the iPhone's folder picker reach an Obsidian Sync vault?

Status: resolved
Type: HITL, task
Labels: wayfinder:task
Part of: [Note sync](../map.md)
Blocked by: None
Sources: [How do the Mac and the iPhone share one vault without overwriting each other?](07-two-writers.md)

## Question

Apple's and Obsidian's docs don't say whether another app can pick the Obsidian Sync vault that sits "On My iPhone" in Obsidian's folder. On the user's iPhone, with a throwaway test vault and no real notes, check whether a document picker for folders offers that vault. If it does, check whether a file written there appears in Obsidian on the iPhone and on the Mac. Record the iOS and Obsidian versions and the result. The result decides whether the iPhone supports Obsidian Sync vaults.

## Resolution

2026-12-23, out of scope. The user dropped Obsidian Sync vaults on the iPhone, so the test never ran and whether the picker reaches such a vault stays unknown.

OpenBean on the iPhone writes to iCloud Drive vaults only. With an Obsidian Sync vault, the Mac writes the notes. Ticks and edits the user makes in Obsidian on the iPhone still come back once Obsidian has synced them to the Mac.
