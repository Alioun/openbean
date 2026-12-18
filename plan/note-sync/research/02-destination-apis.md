# What Reminders, Todoist, Notion and Apple Notes offer for two-way sync

Research for [issue 02](../issues/02-destination-apis.md) of the [Note sync map](../map.md). Researched on 2026-12-18 from first-party documentation only. No account, token or user data was used. The Notes scripting dictionary was read from the system's own `Notes.app` with `sdef`, which contains no user content.

## Short answer

- **Reminders (EventKit)** is the best next destination. It writes, reads back ticks and title edits, hands out ids and posts a change notification on the Mac and the iPhone. It needs no account and no token.
- **Todoist** is the best cloud destination. Its Sync API returns only what changed since the last `sync_token`, ids are opaque strings, and a tick, a reopen and a title edit are all visible in that delta. Webhooks need a public HTTPS server, so a desktop app polls.
- **Notion** works but costs more per round trip. It has no delta feed, so read-back means querying a database by `last_edited_time`. Its OAuth token exchange needs a client secret, which an open-source app cannot keep. A personal access token fits a single user.
- **Apple Notes** cannot be a two-way destination. The Mac can write and read through AppleScript, but only from an app that is not sandboxed, with the user's Automation consent. iOS has no public API. No change notification exists, and no documented property exposes checklist ticks.
- **The Mac app is not sandboxed today.** `App/project.yml` gives the macOS target no entitlements file, and `bin/release` signs with hardened runtime and no entitlements. The Mac App Store limits below apply only if that distribution ever changes. The hardened runtime limits apply now.

## Where OpenBean stands

| Fact | Source |
| --- | --- |
| The macOS target has no `.entitlements` file. Only the iOS target has one, for Wi-Fi hotspot access. | `App/project.yml` lines 32 to 85 and 122 to 128 |
| Release builds use `ENABLE_HARDENED_RUNTIME=YES` and `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`, are notarized and ship as a DMG with Sparkle. | `bin/release` lines 84 to 125 |
| The README says there is no App Store or TestFlight build. | `README.md` line 92 |
| Secrets such as LLM keys already live in a generic-password Keychain item with service "OpenBean". It is device-local and not synchronizable. | `App/Shared/Support.swift` lines 74 to 100 |

## Apple Reminders (EventKit)

| Topic | Finding | Source |
| --- | --- | --- |
| Write | `EKReminder(eventStore:)` plus `save(_:commit:)`. Documented fields are title, notes, url, due and start date components, priority, alarms, recurrence, `isCompleted` and `completionDate`. The pages document no tag, subtask or section property. | [EKReminder](https://developer.apple.com/documentation/eventkit/ekreminder), [EKCalendarItem](https://developer.apple.com/documentation/eventkit/ekcalendaritem) |
| Stable id | `calendarItemIdentifier` is a local id. Apple warns that "a full sync with the calendar will lose this identifier". `calendarItemExternalIdentifier` "allows you to access the same event or reminder across multiple devices", but duplicates can exist, and for Exchange it differs between iOS and macOS. Store both, and write OpenBean's own to-do id into `notes` or `url` as the real key. | [calendarItemIdentifier](https://developer.apple.com/documentation/eventkit/ekcalendaritem/calendaritemidentifier), [calendarItemExternalIdentifier](https://developer.apple.com/documentation/eventkit/ekcalendaritem/calendaritemexternalidentifier) |
| Read back | `fetchReminders(matching:completion:)` with `predicateForReminders(in:)`, `predicateForCompletedReminders(withCompletionDateStarting:ending:calendars:)` or `predicateForIncompleteReminders(...)`. Only committed reminders appear. `calendarItem(withIdentifier:)` looks one up by id. `lastModifiedDate` is documented on every item. | [fetchReminders](https://developer.apple.com/documentation/eventkit/ekeventstore/fetchreminders(matching:completion:)), [completed predicate](https://developer.apple.com/documentation/eventkit/ekeventstore/predicateforcompletedreminders(withcompletiondatestarting:ending:calendars:)), [EKEventStore](https://developer.apple.com/documentation/eventkit/ekeventstore) |
| Change notifications | `EKEventStoreChanged` fires "whenever changes are made to the Calendar database, including adding, removing, and changing events or reminders. Individual changes are not described." The app must refetch what it holds. One refetch of its own list plus a `lastModifiedDate` comparison replaces polling each item. A typed version, `EKEventStore.EventStoreChanged`, exists from OS 26. The docs say nothing about delivery to a suspended iOS app, so assume none. | [EKEventStoreChangedNotification](https://developer.apple.com/documentation/eventkit/ekeventstorechangednotification), [EventStoreChanged](https://developer.apple.com/documentation/eventkit/ekeventstore/eventstorechanged) |
| Auth | The app cannot ask for read-only access. Reading needs full access: `requestFullAccessToReminders(completion:)`, macOS 14 and iOS 17 and later. The user is prompted once. Without `NSRemindersFullAccessUsageDescription` iOS "automatically denies any access request". | [Accessing the event store](https://developer.apple.com/documentation/eventkit/accessing-the-event-store), [requestFullAccessToReminders](https://developer.apple.com/documentation/eventkit/ekeventstore/requestfullaccesstoreminders(completion:)), [NSRemindersFullAccessUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsremindersfullaccessusagedescription) |
| Limits | No rate limit is documented. | [EKEventStore](https://developer.apple.com/documentation/eventkit/ekeventstore) |
| Mac | The Calendars entitlement `com.apple.security.personal-information.calendars` is required for sandboxed apps. Its page says to add it under App Sandbox or Hardened Runtime, so the notarized DMG needs it too. The macOS `Info.plist` also needs the usage string. | [Calendars entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.personal-information.calendars), [Accessing the event store](https://developer.apple.com/documentation/eventkit/accessing-the-event-store) |
| iOS | Only the usage string in `Info.plist`. No entitlement. | [Accessing the event store](https://developer.apple.com/documentation/eventkit/accessing-the-event-store) |
| App Store | Guideline 2.4.5(i) asks Mac App Store apps to be sandboxed and to modify other apps' user data, "such as ... Calendar entries", only through the appropriate macOS APIs. EventKit is that API. Guideline 5.1.1(iii) asks for data minimization. Reminders has no write-only level, so the full-access prompt is the least that works. | [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) |

Caveats for the build:

- Objects must not cross event stores, and a store should outlive the objects fetched from it ([EKEventStore](https://developer.apple.com/documentation/eventkit/ekeventstore)). Keep one store per process.
- `refresh()` merges an object held in memory with the latest saved values, and returns false when it is gone ([EKObject](https://developer.apple.com/documentation/eventkit/ekobject), [EKEventStoreChangedNotification](https://developer.apple.com/documentation/eventkit/ekeventstorechangednotification)).
- Whether the Mac and the iPhone write the same list through iCloud without duplicates is not documented. Test it on two devices before the slice depends on it.

## Todoist

| Topic | Finding | Source |
| --- | --- | --- |
| Write | REST `POST /api/v1/tasks`, `POST /api/v1/tasks/{id}` for edits, `.../close` and `.../reopen`. Sync commands `item_add`, `item_update`, `item_complete`, `item_uncomplete`. `item_update` cannot complete or uncomplete a task. `content` and `description` accept Markdown. | [Tasks](https://developer.todoist.com/api/v1/tasks.md), [Sync tasks](https://developer.todoist.com/api/v1/sync/tasks.md) |
| Stable id | Task `id` is an opaque string. API v1 made the old "v2 id" the main id and removed the numeric ids, and an `id_mappings` endpoint translates stored v9 ids. A task also has a `url` deep link, as the webhook sample shows. Temporary `tmp-` ids are client-side only and invalid on the server. | [Migrating from v9](https://developer.todoist.com/api/v1/migrating-from-v9.md), [Ids](https://developer.todoist.com/api/v1/ids.md), [Introduction](https://developer.todoist.com/api/v1/introduction.md), [Webhooks](https://developer.todoist.com/api/v1/webhooks.md) |
| Read back | A Sync task carries `content`, `checked`, `completed_at`, `is_deleted` and `updated_at`. REST `GET /tasks` returns only active tasks. Completed tasks come from `GET /tasks/completed/by_completion_date`, which covers up to 3 months per call and pages 50 items by default. | [Sync tasks](https://developer.todoist.com/api/v1/sync/tasks.md), [Tasks](https://developer.todoist.com/api/v1/tasks.md) |
| Change notifications | Delta query: the first `/sync` call uses `sync_token=*`, and each later call with the returned token "will return only the updated resource data". Webhooks send `item:added`, `item:updated`, `item:completed`, `item:uncompleted` and `item:deleted`. They need an HTTPS URL without a port, and the docs say events may arrive late, out of order or not at all. A user's webhook fires only after that user completes the app's OAuth flow. | [Sync overview](https://developer.todoist.com/api/v1/sync/overview.md), [Webhooks](https://developer.todoist.com/api/v1/webhooks.md) |
| Auth | A personal API token from the account's integrations settings, sent as `Authorization: Bearer`. For other users, OAuth 2 with scopes `data:read`, `data:read_write` and `data:delete`. Apps from the App Management Console need a `client_secret`. A public client can instead use a Client ID Metadata Document or Dynamic Client Registration with `token_endpoint_auth_method: none` and PKCE. The metadata document must sit at a public HTTPS URL, and redirect URIs must be HTTPS. | [Authorization](https://developer.todoist.com/api/v1/authorization.md) |
| Token lifetime | New OAuth apps get access tokens that expire after one hour and refresh tokens that rotate on every use. Reusing a consumed refresh token after 60 seconds revokes every token of the user for that app. The docs do not state an expiry for personal tokens. | [Authorization](https://developer.todoist.com/api/v1/authorization.md) |
| Limits | Per user, 1000 partial sync requests and 100 full sync requests per 15 minutes. A request body is at most 1 MiB. One request takes at most 100 commands. Standard requests time out after 15 seconds. The API is free, and some features depend on the plan. | [Request limits](https://developer.todoist.com/api/v1/request-limits.md), [Introduction](https://developer.todoist.com/api/v1/introduction.md) |
| Retries | Each command carries a client `uuid`. Todoist skips a repeat of a successful command and remembers the uuid for at least 14 days. That makes an offline queue safe to replay. | [Sync overview](https://developer.todoist.com/api/v1/sync/overview.md) |
| Mac and iOS | Plain HTTPS. A sandboxed Mac app needs `com.apple.security.network.client`, which the unsandboxed app does not. iOS needs nothing extra. | [network.client](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client) |
| App Store | Guideline 5.1.2(i) requires disclosure and explicit permission before personal data goes to a third party, "including with third-party AI". Guideline 5.2.2 requires permission under the service's terms. Sending summaries to Todoist is such a transfer. | [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) |

Unverified from the docs: the Sync overview never says outright that a completion arrives as a changed `items` entry with `checked: true` in a delta. The task schema and the `item:completed` webhook strongly imply it. A prototype against a throwaway account should confirm it before the slice relies on it.

## Notion

| Topic | Finding | Source |
| --- | --- | --- |
| Write | Create a page in a data source with a Title and a Checkbox property, or append `to_do` blocks to a page. Update with the page and block endpoints. Each write needs the "Insert content" or "Update content" capability. | [Capabilities](https://developers.notion.com/reference/capabilities.md), [Block](https://developers.notion.com/reference/block.md), [Create a page](https://developers.notion.com/reference/post-page.md) |
| Stable id | Page and block ids are UUIDs. A `to_do` block has `checked` and every block has `last_edited_time`. OpenBean's own to-do id can live in a text property of the row. | [Block](https://developers.notion.com/reference/block.md) |
| Read back | Database rows: query the data source with a filter or a sort on `last_edited_time`, which Notion names as the way "to fetch only recently changed pages". Blocks: list a page's children and compare `checked` and `last_edited_time`. There is no per-account delta feed. | [Query a data source](https://developers.notion.com/reference/query-a-data-source.md), [Block](https://developers.notion.com/reference/block.md) |
| Change notifications | Webhooks exist for internal connections, OAuth integrations and public integrations, not for personal access tokens. The URL must be public HTTPS, and "endpoints in localhost are not reachable". Events carry ids and metadata, and the app then fetches the object. `page.properties_updated` and `page.content_updated` are aggregated, so they arrive up to about a minute late. Delivery is at-most-once with up to 8 retries and no ordering guarantee. A desktop app has no such endpoint and polls. | [Connections and tokens](https://developers.notion.com/guides/connections-and-tokens/overview.md), [Webhooks](https://developers.notion.com/reference/webhooks.md), [Event types and delivery](https://developers.notion.com/reference/webhooks-events-delivery.md) |
| Auth | Three usable options. A personal access token acts as its creator and needs no page sharing. An internal connection token acts as a bot and needs each page shared with it, and a workspace owner creates it. OAuth needs a client id and a client secret, which the token exchange sends as HTTP Basic credentials. An open-source binary cannot keep that secret. | [Personal access tokens](https://developers.notion.com/guides/connections-and-tokens/personal-access-tokens.md), [Authorization](https://developers.notion.com/guides/get-started/authorization.md) |
| Token creation | On the Free plan only workspace owners can create a personal access token. A Plus workspace allows every member. The token is shown once. Guests and restricted members cannot create one. | [Personal access tokens](https://developers.notion.com/guides/connections-and-tokens/personal-access-tokens.md) |
| Limits | Per connection, 180 requests per minute on plans below Business and 600 on Business and Enterprise, plus a workspace-wide budget. Querying a data source is limited to about 3 requests per second. A 429 carries `Retry-After`, and 529 means overload. Payloads hold at most 1000 blocks and 500 KB. Rich text holds 2000 characters per object and arrays 100 elements. | [Request limits](https://developers.notion.com/reference/request-limits.md) |
| Block quota | Free workspaces have a lifetime block limit of 1000 blocks with two or more members, and 5000 for a single-member workspace created from 2026-11-23. Older single-member workspaces have none. Paid workspaces have none. The limit applies to internal connections and workspace-scoped OAuth, not to personal access tokens. | [Workspace block limits](https://developers.notion.com/reference/workspace-block-limits.md) |
| Mac and iOS | Plain HTTPS on both, with the same notes on `network.client` as Todoist. | [network.client](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client) |
| App Store | The same Guideline 5.1.2(i) and 5.2.2 notes as Todoist. | [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) |

Notes for the build:

- Model to-dos as rows of one database, not as `to_do` blocks inside diary pages. A row has one id, one `last_edited_time` and a queryable checkbox. Blocks make read-back a walk over page trees.
- The API version in the current docs is `2026-12-01`. Data sources, which replaced databases in queries, arrived in `2025-09-03`.
- Page and block text comes back as rich text. A title edit made in Notion reads back as a changed property, and the app compares it with the last text it wrote.

## Apple Notes

| Topic | Finding | Source |
| --- | --- | --- |
| Write on Mac | AppleScript or Scripting Bridge against `com.apple.Notes`. The dictionary includes the Cocoa Standard suite, which supplies `make`. A note has `name`, `body` (HTML), `plaintext`, `creation date`, `modification date`, `password protected` and `shared`. Folders and accounts are in the dictionary too. | Notes scripting dictionary from `sdef /System/Applications/Notes.app` |
| Write on iOS | No public API found. The documented write path is user-driven, for example `UIActivityViewController`. The App Intents schema `notes.createNote` exists for an app's own notes feeding Apple Intelligence, not for writing into the Notes app. | [UIActivityViewController](https://developer.apple.com/documentation/uikit/uiactivityviewcontroller), [createNote schema](https://developer.apple.com/documentation/appintents/appschema/notesintent/createnote) |
| Stable id | A note has a read-only `id`, "the unique identifier of the note". The dictionary does not describe its format. | Notes scripting dictionary |
| Read back | A note's `body` and `plaintext` can be read, and `modification date` shows that it changed. No property or element exposes checklist items or their ticked state, so a tick cannot be read back by a documented route. A third-party report says the same, but this research did not test it. | Notes scripting dictionary, [notebook issue 153](https://github.com/lukaskaibel/notebook/issues/153) |
| Change notifications | None. The dictionary defines no events. Reading means polling `modification date`. | Notes scripting dictionary |
| Auth | Automation consent. An app needs `NSAppleEventsUsageDescription`, and a hardened-runtime app also needs the `com.apple.security.automation.apple-events` entitlement. The user approves once in a system prompt. | [NSAppleEventsUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsappleeventsusagedescription), [Apple Events entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.automation.apple-events) |
| Sandbox | A sandboxed app cannot send Apple events to another app without `com.apple.security.scripting-targets` or the `temporary-exception.apple-events` entitlement. Notes declares one scripting access group, `com.apple.Notes.openlocation`, and it covers only the `open note location` command. Note creation is outside it. | [Temporary exception entitlements](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/AppSandboxTemporaryExceptionEntitlements.html), Notes scripting dictionary |
| Mac App Store | An Apple developer forum thread from August 2026 asked exactly this. As the page was relayed by a summarizing fetch, not read verbatim, the quote needs a recheck. DTS answered that using a temporary exception to get around sandbox restrictions "is not permitted" and that "there is no direct, publicly accessible API that enables a sandboxed application to create a system Note". It advised filing an enhancement request. | [Apple developer forums, thread 840990](https://developer.apple.com/forums/thread/840990) |
| Limits | No rate limit is documented. | None found |
| Mac | Works from the notarized DMG with the Automation prompt and the Apple Events entitlement, since `bin/release` signs with hardened runtime. | `bin/release` line 122 |
| iOS | Nothing to build. | See Write on iOS |

What Apple Notes cannot do for OpenBean:

- It cannot read back a tick, because no documented property exposes checklist state.
- It has no change notification, no iOS API and no sandbox-compatible write path.
- A user's edit reaches OpenBean only by polling `modification date` and diffing the HTML body.

## Comparison at a glance

| | Reminders | Todoist | Notion | Apple Notes |
| --- | --- | --- | --- | --- |
| Write on Mac and iOS | Yes, both | Yes, both | Yes, both | Mac only, unsandboxed |
| Stable id | Yes, two kinds, with caveats | Yes, opaque string | Yes, UUID | Yes on Mac, format undocumented |
| Read back a tick | Yes | Yes, delta shows `checked` | Yes, by query | Not documented |
| Read back a title edit | Yes | Yes | Yes | Whole-body diff only |
| Change signal | Notification, in process | Delta by `sync_token`, webhook needs a server | Query by `last_edited_time`, webhook needs a server | None |
| Credential | System permission | Token or OAuth with PKCE | Personal access token | System permission |
| Account needed | No | Yes | Yes | No |
| Documented rate limit | None | 1000 partial and 100 full syncs per 15 min | 180 per minute on lower plans | None |

## Open for later tickets

### Order after the Obsidian core

1. **Reminders.** It has no account, no credential and no rate limit. It reaches both devices through the same EventKit API. The Mac release needs one new entitlement and a usage string. Run the two-device duplicate test first.
2. **Todoist.** It gives the cleanest cloud round trip. Build on the Sync API with a stored `sync_token`, one batched write per sync and a `uuid` per command. Start with a pasted personal token.
3. **Notion.** Build it after Todoist, as a database of to-do rows, with a personal access token. It may stay fork-only, as the map allows, because its limits and quotas depend on the user's plan.
4. **Apple Notes.** Treat it as a one-way, Mac-only, notarized-build export, or drop it. The map's flow-back goal for ticks cannot be met there, and titles only by a body diff. Whether to build a write-only export is a product decision for the coordinator.

### Cross-cutting points for the Obsidian core and the stable to-do model

- Each destination's id is separate from OpenBean's own to-do id. The ticket on stable to-dos should store a map from OpenBean id to each destination's id, plus the last text written, so a title edit and a conflict are detectable.
- Reminders and Todoist round-trip a title, a completion flag and a date. Neither has a documented field for section markers or privacy tags, so those stay in OpenBean's own state.
- Every cloud destination sends personal text to a third party. The privacy model ticket should decide whether a "private" conversation is ever allowed to reach Todoist or Notion, and App Review Guideline 5.1.2(i) asks for explicit consent in any App Store build.

### Credential storage

- Keep each token in the Keychain through the existing `Keychain` helper, as the LLM keys are. Never write a token into the vault, a rules file, a note or the repository. The rules file names a credential by label only.
- The default is device-local. `kSecAttrSynchronizable` would share one token between the Mac and the iPhone through iCloud Keychain, but Apple notes that updating or deleting such an item "affects all copies". Offer it as an opt-in, and decide that with the privacy model ticket.
- Todoist OAuth is a poor fit for a token shared between devices. Refresh tokens rotate, and replaying a consumed one revokes every token of the user for that app. If OAuth ever replaces the personal token, each device authorizes separately and stores its own refresh token.
- Notion OAuth needs a client secret an open-source app cannot hold. Use a personal access token, or let a user create their own OAuth integration and enter its client id and secret.
- A Todoist personal token and a Notion personal access token are bearer secrets with the user's full permissions. The Settings screen should say what each grants, because Notion's token reaches every page its creator can see.

### Things a prototype must settle

- Whether a Reminders list written by both the Mac and the iPhone converges without duplicates, and whether `EKEventStoreChanged` arrives while the iOS app runs in a background processing task.
- Whether Todoist's incremental sync returns a completed task as an `items` entry with `checked: true`, and a reopened one as `checked: false`.
- Whether a Notion personal access token can create database rows and read them back with the stated capabilities on a Free plan.
- Whether the Notes `body` HTML shows a checklist item and its state. Test it with a throwaway note in a scratch account on a test Mac, not with the user's notes.
