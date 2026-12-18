# What do Reminders, Todoist, Notion and Apple Notes offer for two-way sync?

Status: open
Type: AFK, research
Labels: wayfinder:research
Part of: [Note sync](../map.md)
Blocked by: None
Sources: charting of the note sync map, 2026-12-18

## Question

For each of Apple Reminders (EventKit), Todoist, Notion and Apple Notes, find:

- How a Mac app and an iOS app write a to-do or a note, and which permission, entitlement or token it needs.
- Whether an item gets a stable id OpenBean can store, and how OpenBean reads back a completion, a reopen or an edited title.
- Change notifications or a delta query, so read-back avoids polling every item.
- Rate limits, sandbox limits and App Store limits that matter for an open-source app.

Answer with primary sources. Mark anything a destination cannot do, such as reading back from Apple Notes.
