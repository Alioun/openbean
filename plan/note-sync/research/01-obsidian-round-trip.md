# Research: how OpenBean can write Obsidian notes and read them back safely

Ticket: [How can OpenBean write Obsidian notes it can read back safely?](../issues/01-obsidian-round-trip.md). Map: [Note sync](../map.md). Researched 2026-12-18.

No vault, library, recording or user data was read. Every fact below comes from a vendor doc, a plugin's own docs or an Apple doc. Facts the docs do not state are listed as gaps, so nothing here is inferred silently.

## Short answer

- **Anchors.** Obsidian documents three anchors that a program can write: YAML properties, block ids (`^id`, letters, digits and dashes) and comments. `%%` comments are Obsidian only, and `<!-- -->` is the form for other apps. No Obsidian page says that Obsidian keeps any of them byte for byte when the user edits around them. That needs a test against a demo vault.
- **To-dos.** Core Obsidian has `- [ ]` and `- [x]` with no id. The Tasks plugin adds an id as `🆔 abc` or `[id:: abc]`, and Dataview reads `[id:: …]` as a plain inline field and a trailing `^id` as `blockId`. A Markdown editor outside Obsidian sees only `[ ]`, `[x]` and `[X]` as checkboxes. Every other bracket character is text.
- **Two writers.** The docs say Obsidian refreshes the vault on external changes. They do not say what happens when the file is open in the editor. The plugin API guarantees an atomic read-modify-write only inside Obsidian.
- **Conflict files.** Obsidian Sync merges Markdown with diff-match-patch by default and makes a `(Conflicted copy …)` file only when the user turns that on per device. iCloud reports a second `NSFileVersion` per conflict. Apple's docs name no conflict file pattern.
- **Detection.** A coordinated write notifies `NSFilePresenter` objects, a low-level write does not. On iOS the user picks the vault folder in a document picker and the app keeps a bookmark. On the Mac the same works through a security-scoped bookmark.

## 1. Stable anchors inside a note

### Frontmatter properties

- Obsidian stores properties as YAML at the top of the file. It accepts JSON, but "the JSON block will be read, interpreted, and saved as YAML". Source: [Properties](https://obsidian.md/help/properties).
- Any property name is allowed. Obsidian ships `tags`, `aliases` and `cssclasses` as defaults. The type of a name is the same across the vault. Source: [Properties](https://obsidian.md/help/properties).
- Each name must be unique in a note. The order of the pairs does not matter. Nested properties are not supported in the editor. Source: [Properties](https://obsidian.md/help/properties).
- Types are Text, List, Number, Checkbox, Date, Date & time and Tags. Text is a single line. Source: [Properties](https://obsidian.md/help/properties).
- Gap: the page does not say whether Obsidian rewrites, reorders or drops comments in YAML it did not write when the user edits a property. Only the JSON to YAML conversion is stated.

### Block ids

- A block id is `^` plus letters A to Z, a to z, digits and dashes. Source: [Internal links, block identifiers](https://obsidian.md/help/links).
- On a paragraph, the id goes after a space at the end of the line. For a list, a quote, a callout or a table, the id goes on its own line with a blank line before and after. On a single list item, it can sit on the bullet line. Source: [Internal links](https://obsidian.md/help/links).
- Obsidian offers a picker for ids and creates one when the user links to a block. A program may write its own readable id such as `^quote-of-the-day`. Source: [Internal links](https://obsidian.md/help/links).
- "Block references are specific to Obsidian and not part of the standard Markdown format." Source: [Internal links](https://obsidian.md/help/links).
- Gap: the docs do not say what Obsidian does with a block id when the user moves or splits the block. They cover link updates on rename only.

### Comments

- `%%text%%` is an Obsidian comment. It shows in the editor and is hidden in Reading view. A block comment starts at a line that begins with `%%` and ends at the next `%%`. An unclosed block hides the rest of the note in Reading view. Source: [Basic formatting syntax, comments](https://obsidian.md/help/syntax).
- For other apps the docs say "use an HTML comment, `<!-- -->`". Source: [Basic formatting syntax](https://obsidian.md/help/syntax).
- Gap: no page says Obsidian keeps either comment form when the user edits the lines around it. The docs only describe how each form renders.

## 2. Task syntax with an id and a done state

### Core Obsidian

- A task is `- [ ] text`. Done is `- [x] text`. "You can use any character inside the brackets to mark it as complete." Source: [Basic formatting syntax](https://obsidian.md/help/syntax).
- Core Obsidian has no id field. A task can still carry a trailing block id.

### Tasks plugin

- The emoji format writes the id as `🆔 dcf64c` and dependencies as `⛔ dcf64c,0h17ye`. Done is `✅ 2023-04-17`. Source: [Tasks emoji format](https://github.com/obsidian-tasks-group/obsidian-tasks/blob/57b1fcb/docs/Reference/Task%20Formats/Tasks%20Emoji%20Format.md).
- The Dataview format writes `[id:: dcf64c]`, `[dependsOn:: dcf64c,0h17ye]` and `[completion:: 2023-04-17]`. Tasks always rewrites brackets as `[]`. Source: [Tasks Dataview format](https://github.com/obsidian-tasks-group/obsidian-tasks/blob/57b1fcb/docs/Reference/Task%20Formats/Dataview%20Format.md).
- Tasks reads and writes one format at a time. With the Dataview format on, it no longer reads its own emoji. Source: [About task formats](https://github.com/obsidian-tasks-group/obsidian-tasks/blob/57b1fcb/docs/Reference/Task%20Formats/About%20Task%20Formats.md).
- An id may use letters, digits, `_` and `-`. It is meant to be unique across the vault, and Tasks does not check that. Source: [Task dependencies](https://github.com/obsidian-tasks-group/obsidian-tasks/blob/57b1fcb/docs/Getting%20Started/Task%20Dependencies.md).
- Tasks reads a line backwards from the end and stops at the first value it does not know. Only block links (`^link-name`) and tags may follow the metadata. Text after a date breaks the date. Source: [Tasks Getting Started, order of metadata](https://github.com/obsidian-tasks-group/obsidian-tasks/blob/57b1fcb/docs/Getting%20Started/Getting%20Started.md).
- Tasks gives a task a done date when its status type changes to DONE and removes it when the type leaves DONE. A status character Tasks does not know becomes `Unknown`, type TODO, and toggles to `x`. Source: [Tasks statuses](https://github.com/obsidian-tasks-group/obsidian-tasks/blob/57b1fcb/docs/Getting%20Started/Statuses.md).
- A global filter such as `#task` can limit which checkboxes Tasks treats as tasks. Source: [Global filter](https://github.com/obsidian-tasks-group/obsidian-tasks/blob/57b1fcb/docs/Getting%20Started/Global%20Filter.md).

### Dataview

- Task lines accept inline fields as `[key:: value]` or `(key:: value)`. `completion` has the shorthand `✅YYYY-MM-DD`. Source: [Dataview task metadata](https://blacksmithgu.github.io/obsidian-dataview/annotation/metadata-tasks/).
- Built-in task fields include `status` (the bracket character), `checked` (any non-space character), `completed` (this task only, false for `[-]`), `fullyCompleted` and `blockId`. Source: [Dataview task metadata](https://blacksmithgu.github.io/obsidian-dataview/annotation/metadata-tasks/).

### Plain Markdown editors

- GitHub Flavored Markdown treats `[ ]` as unchecked and `[x]` or `[X]` as checked. Another character does not make a task marker, so `[-]` or `[?]` stays text. The spec's own text gives no example for this, so it is a reading of the definition. Source: [GFM spec, task list items](https://github.github.com/gfm/#task-list-items-extension-).
- Emoji fields, `[id:: …]` and `^id` are ordinary text to such an editor. They survive as long as the editor does not rewrite the line. Obsidian's own pages say `^id` links "won't work outside of Obsidian". Source: [Internal links](https://obsidian.md/help/links).

## 3. Writing a file the user has open, and sync conflicts

### Writing while Obsidian has the file open

- "Obsidian automatically refreshes your vault to keep up with any external changes." Source: [How Obsidian stores data](https://obsidian.md/help/data-storage).
- The plugin guide says `cachedRead()` behaves like `read()` "as soon as the file system notifies Obsidian that the file has changed from the outside". It adds that `Vault.process()` guarantees the file does not change between the read and the write, and that a plugin should prefer it. Source: [Vault guide](https://github.com/obsidianmd/obsidian-developer-docs/blob/663ebfc/en/Plugins/Vault.md).
- `Vault.process()` is an atomic read, change and save of a note inside Obsidian. Source: [Vault.process](https://docs.obsidian.md/Reference/TypeScript+API/Vault/process).
- Gap: no page covers an external write to a note that is open in the editor with unsaved typing. The user's changes and the external write could meet, and the docs do not say which one wins. This needs a test against a demo vault on Mac and iOS.
- Gap: the docs do not say whether Obsidian uses `NSFileCoordinator` or `NSFilePresenter`.
- Symlinked files are not watched. "Changes performed outside of Obsidian aren't watched for." Source: [Symbolic links and junctions](https://github.com/obsidianmd/obsidian-help/blob/50c20c5/en/Files%20and%20folders/Symbolic%20links%20and%20junctions.md).

### What Apple's coordination guarantees

- `NSFileCoordinator` coordinates reads and writes "among multiple processes and objects in the same process". Presenters are told before the change happens. Source: [NSFileCoordinator](https://developer.apple.com/documentation/foundation/nsfilecoordinator).
- "Your presenter objects are not notified about changes made directly using low-level read and write calls to the file. Only changes that go through a file coordinator result in notifications." Source: [NSFilePresenter](https://developer.apple.com/documentation/foundation/nsfilepresenter).
- The `.forReplacing` writing option is for replacing a file. Apple says: "Do not use this method when simply updating the contents of the existing file." Source: [forReplacing](https://developer.apple.com/documentation/foundation/nsfilecoordinator/writingoptions/forreplacing).
- `presentedItemDidChange()` reports content and attribute changes, so Apple suggests comparing the modification date before rereading. Source: [presentedItemDidChange()](https://developer.apple.com/documentation/foundation/nsfilepresenter/presenteditemdidchange()).

### Obsidian Sync

- Markdown files merge with Google's diff-match-patch. Other files, canvases included, use "last modified wins". Source: [Troubleshoot Obsidian Sync, conflict resolution](https://github.com/obsidianmd/obsidian-help/blob/50c20c5/en/Obsidian%20Sync/Troubleshoot%20Obsidian%20Sync.md).
- Since Obsidian 1.9.7, a device can instead create a conflict file named `original-note-name (Conflicted copy device-name YYYYMMDDHHMM).md`. The default is to merge, and the setting is per device. The conflict file holds the changes from the device that found the conflict, and the original keeps the remote version. Source: same page.
- Automatic merging "may sometimes create duplicate text or formatting problems". Source: same page.
- A note created locally and also downloaded from remote within a couple of minutes keeps the remote version without a merge. The page names daily notes and Templater as the usual cause. Source: same page.
- Sync runs only while Obsidian runs: "files are only synced when Obsidian is running". Source: [Sync FAQ](https://github.com/obsidianmd/obsidian-help/blob/50c20c5/en/Obsidian%20Sync/Frequently%20asked%20questions.md).
- Sync skips files and folders that start with a dot, except `.obsidian`. The file size limit is 5 MB on Standard and 200 MB on Plus. Source: [Sync settings](https://github.com/obsidianmd/obsidian-help/blob/50c20c5/en/Obsidian%20Sync/Sync%20settings%20and%20selective%20syncing.md) and the FAQ above.
- Obsidian recommends against a second sync service beside Sync. Files that a service offloads look deleted to Sync. Source: Sync FAQ.
- Gap: the docs do not say how Sync detects a change that another app made on disk.

### iCloud Drive

- Obsidian says iCloud syncs vaults between iOS and macOS. On iOS the vault must sit in `iCloud Drive/Obsidian/<vault>`. Windows may duplicate or corrupt files. Source: [Sync your notes across devices](https://obsidian.md/help/sync-notes).
- Obsidian advises "Keep Downloaded" on macOS 15 and later, or turning off Optimize Mac Storage on earlier versions, so files are not offloaded. Source: same page.
- Apple: "additional file versions may be created in cases where two different computers attempt to save the file to the cloud at the same time. In that case, one file is chosen as the current version and any other versions are tagged as being in conflict". The presenters get the conflict versions. Source: [NSFileVersion](https://developer.apple.com/documentation/foundation/nsfileversion).
- A conflict stays until the app marks each version `isResolved = true` and removes it. Unresolved versions keep syncing and use the user's iCloud quota. Source: [isResolved](https://developer.apple.com/documentation/foundation/nsfileversion/isresolved).
- `ubiquitousItemHasUnresolvedConflictsKey` reports whether a file has open conflicts. Source: [ubiquitousItemHasUnresolvedConflictsKey](https://developer.apple.com/documentation/foundation/urlresourcekey/ubiquitousitemhasunresolvedconflictskey).
- Gap: Apple's docs give no file name pattern for a conflict in iCloud Drive. A separate file would show up only if some other process copies the version out. The Obsidian pages describe no iCloud conflict handling.

## 4. How a Mac app and an iOS app detect changes in a vault folder

### Access

- **iOS folder picker.** `UIDocumentPickerViewController` with the `folder` type returns a security-scoped URL. It gives recursive access, "which includes accessing any new items you add to the directory in the future", and the app "can even save a bookmark for this URL". Source: [Providing access to directories](https://developer.apple.com/documentation/uikit/providing-access-to-directories).
- **Using the URL.** Call `startAccessingSecurityScopedResource()` before, use a file coordinator for every read or write, and call `stopAccessingSecurityScopedResource()` after. Each start needs a stop, or the app leaks kernel resources and can lose the ability to add locations. Sources: same guide and [startAccessingSecurityScopedResource()](https://developer.apple.com/documentation/foundation/nsurl/startaccessingsecurityscopedresource()).
- **Bookmarks.** `bookmarkData` can follow a moved or renamed file. A security-scoped bookmark fails to resolve for another code signing identity. The `withSecurityScope` option is listed for macOS only. On iOS the bookmark comes from the picker's URL. Sources: [bookmarkData](https://developer.apple.com/documentation/foundation/nsurl/bookmarkdata(options:includingresourcevaluesforkeys:relativeto:)) and [withSecurityScope](https://developer.apple.com/documentation/foundation/nsurl/bookmarkcreationoptions/withsecurityscope).
- **iCloud ubiquity.** `url(forUbiquityContainerIdentifier:)` opens an app's own container and needs the `com.apple.developer.ubiquity-container-identifiers` entitlement. Source: [url(forUbiquityContainerIdentifier:)](https://developer.apple.com/documentation/foundation/filemanager/url(forubiquitycontaineridentifier:)). Obsidian's iCloud folder belongs to Obsidian, so OpenBean reaches it through the picker or a bookmark. This is a reading of the two sources, and no page states it.
- **Offloaded files.** `startDownloadingUbiquitousItem(at:)` starts a download, and `ubiquitousItemDownloadingStatusKey` tells whether a local copy is current. Sources: [startDownloadingUbiquitousItem(at:)](https://developer.apple.com/documentation/foundation/filemanager/startdownloadingubiquitousitem(at:)) and [ubiquitousItemDownloadingStatusKey](https://developer.apple.com/documentation/foundation/urlresourcekey/ubiquitousitemdownloadingstatuskey).

### Change detection

- **File presenter on the vault folder.** One presenter on the folder gets `presentedSubitemDidChange(at:)` for items below it, but only for coordinated changes. Apple suggests presenting a directory when the files sit in one directory. Sources: [presentedSubitemDidChange(at:)](https://developer.apple.com/documentation/foundation/nsfilepresenter/presentedsubitemdidchange(at:)), [presentedItemURL](https://developer.apple.com/documentation/foundation/nsfilepresenter/presenteditemurl) and the NSFilePresenter page above.
- **iOS background.** An app that enters the background with an active presenter "may be terminated by the system in order to prevent deadlock". The app removes the presenter on entering the background and adds it again on return. A coordinated read or write that waits while the process is suspended ends with `NSUserCancelledError`. Sources: [NSFileCoordinator](https://developer.apple.com/documentation/foundation/nsfilecoordinator) and the NSFilePresenter page.
- **Spotlight query.** `NSMetadataQuery` has a gathering phase and a live-update phase, with updates batched at 1.0 second by default. Its search scope list is where iCloud scopes are set. Sources: [NSMetadataQuery](https://developer.apple.com/documentation/foundation/nsmetadataquery) and [searchScopes](https://developer.apple.com/documentation/foundation/nsmetadataquery/searchscopes).
- **FSEvents.** It asks for a notice when "the contents of a directory hierarchy are modified", for example when "the user modifies a file within a project bundle using another application". The page names no platform and was last updated in 2012. Source: [File System Events Programming Guide](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/Introduction/Introduction.html).
- **Dispatch file source.** `makeFileSystemObjectSource` watches a file descriptor. The doc JSON lists no platform versions. Source: [makeFileSystemObjectSource](https://developer.apple.com/documentation/dispatch/dispatchsource/makefilesystemobjectsource(filedescriptor:eventmask:queue:)).
- **Polling.** No source needed. A scan of modification dates is the fallback when the vault sits behind a file provider that sends no notice. No Apple page recommends or forbids it.

### Which facts hold on iOS

| Fact | iOS |
| --- | --- |
| YAML properties, `^id`, `%%`, task syntax in Obsidian | Same Markdown. The help pages do not split by platform. |
| Obsidian Sync merges Markdown and can make a conflict file | Yes. Sync supports iOS, and the 1.9.7 setting is per device. |
| Obsidian Sync runs only while Obsidian runs | Yes. On iOS the app is usually suspended, so a write by OpenBean may wait for Obsidian to open. This is a reading, since no page covers iOS suspension. |
| Obsidian iCloud vault at `iCloud Drive/Obsidian/<vault>` | Yes. Obsidian says so for iOS and iPadOS. |
| Obsidian Sync vault on the device | It sits "On My iPhone" in an Obsidian folder, per [Switch to Obsidian Sync](https://github.com/obsidianmd/obsidian-help/blob/50c20c5/en/Obsidian%20Sync/Switch%20to%20Obsidian%20Sync.md). Whether another app can pick that folder is not stated. |
| Folder picker, security-scoped URL and bookmark | Yes, from iOS 13. |
| `withSecurityScope` bookmark option | No, macOS only. |
| `NSFileCoordinator` and `NSFilePresenter` | Yes, with the background rules above. |
| `NSFileVersion` conflict versions and the download calls | Yes, from iOS 5. |
| FSEvents | Not confirmed. Apple's guide names no iOS support. |

## Open for the grilling tickets

### Section markers

- Which anchor marks a section OpenBean owns? The documented choices are a `%%` comment, an HTML comment, a block id and a property. None has a documented promise that Obsidian keeps it when the user edits nearby. The prototype ticket needs a demo vault to test each one for edits around, inside, above and below the marker.
- A `%%` comment is hidden in Reading view and an unclosed one hides the rest of the note. An HTML comment is hidden in other apps. Which of these costs the user less?
- A block id works as a link target and as the id Dataview reads. It is Obsidian only, and it needs its own line after a list or quote.
- Whether the properties block may carry OpenBean's own keys, such as a privacy label, needs an answer from the YAML gap above.

### Stable to-dos

- Where does the id live? `🆔 abc`, `[id:: abc]` and `^abc` all exist. Tasks reads one task format at a time, so a choice of `🆔` or `[id::]` follows the user's Tasks setting, or OpenBean picks one and states it. The trailing `^abc` is read by both Tasks and Dataview regardless of format.
- The id character set is letters, digits, `_` and `-`. Tasks does not check that an id is unique, so OpenBean has to.
- Order on the line matters to Tasks. Text after the metadata breaks it, and only a block link or tags may follow.
- A tick can arrive as `x`, `X` or any other character. Obsidian treats any character as done and Dataview's `completed` is false for `[-]`. The tick reader must decide which characters mean done, reopened and cancelled.
- Tasks may append `✅ date` when the user ticks a task, so the reader cannot compare whole lines.
- A global filter such as `#task` may hide OpenBean's lines from Tasks if they lack the tag.

### Two writers

- The decision "the vault wins" needs a way to know which parts the user never touched. The docs give no revision counter, so that means a content hash per section stored by OpenBean. That is a design for the grilling ticket, not a finding.
- Two layers of conflict stay outside OpenBean's control. Obsidian Sync can make a conflict file when the user enabled that device setting, and iCloud can keep a second version. "OpenBean writes no second file" holds for OpenBean, but not for the services around it.
- A write while the note is open has no documented outcome. The design should either avoid open notes where it can tell, or take that as the loss window and accept it.
- Writing needs coordination on both devices, and coordinated writes work only with parties that coordinate. Whether Obsidian does is a gap.
- On iOS, Obsidian Sync runs only when Obsidian runs. A to-do ticked on the iPhone in Obsidian reaches the Mac only after Sync has run there, and a note OpenBean wrote on the iPhone reaches the Mac the same way.
- The Mac and the iPhone both write. If the vault lives in iCloud, OpenBean on each device may see a conflict version for a file it wrote, and has to resolve and remove it.

## Gaps this pass could not close

- How Obsidian treats external edits to an open note.
- Whether Obsidian keeps YAML comments, block ids and comment markers around user edits.
- Whether Obsidian uses file coordination.
- The conflict file name in iCloud Drive.
- Platform support for FSEvents and the dispatch file source on iOS.
- How the Tasks plugin rewrites a whole line on toggle, beyond the done date.
