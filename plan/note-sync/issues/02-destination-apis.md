# What do Reminders, Todoist, Notion and Apple Notes offer for two-way sync?

Status: resolved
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

## Resolution

Findings: [`research/destination-apis`](https://github.com/Alioun/openbean/blob/research/destination-apis/plan/note-sync/research/02-destination-apis.md), commit `83ff306`.

- **Reminders.** EventKit writes, reads back ticks and title edits, gives stable ids and posts `EKEventStoreChanged` on Mac and iPhone, with no account and no rate limit. It needs full access and a usage string, and the notarized Mac build needs the Calendars entitlement.
- **Todoist.** Opaque task ids, a `sync_token` delta, and a `uuid` per command so retries are safe. Limits are 1000 partial and 100 full syncs per 15 minutes. Webhooks need a public server, so the app polls. A pasted personal token is the simplest start.
- **Notion.** No delta feed: read-back queries a database by `last_edited_time`. To-dos fit database rows better than `to_do` blocks. OAuth needs a secret an open-source app can't keep, so the user pastes a token. The free plan allows 180 requests per minute.
- **Apple Notes.** Nothing flows back. The Mac can write and read the HTML body through AppleScript, but only outside the sandbox and with Automation consent. iOS has no public API, and ticks are not exposed.
- **Order.** Reminders, then Todoist, then Notion. Apple Notes is a write-only Mac export or dropped.
- **Credentials.** Tokens go in the Keychain through the existing helper, device-local by default with iCloud sync opt-in, never in the vault or the rules file.
- **Sandbox.** The Mac app is not sandboxed today. Hardened-runtime entitlements apply now, sandbox limits only for a Mac App Store build.
- **Unverified.** Whether Todoist's delta reports a completion as `checked: true`, whether Mac and iPhone see the same Reminders list, and whether a Notes body shows checklist state.
