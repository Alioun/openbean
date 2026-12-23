# How does each task app map lists, labels and to-do ids?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: None
Sources: Not yet specified on the map, graduated by [What makes a to-do the same to-do across conversations, days and apps?](05-stable-todos.md)

## Question

For Reminders, Todoist and Notion, decide how the main list and the "Waiting for" list are created and named, how the personal and work labels show up there, where OpenBean keeps the app's item id beside the to-do id, what a link back to the conversation looks like, and what happens to an item the user deletes in the app. Settle the three facts [What do Reminders, Todoist, Notion and Apple Notes offer for two-way sync?](02-destination-apis.md) could not confirm, by a task or by the vault prototype.

## Resolution

Settled with the user on 2026-12-23.

- **Lists.** Settings has one list choice each for Work, Personal and Waiting for. Work and Personal both start on one list named "OpenBean", which OpenBean creates, and each can point at a separate or existing list. Todoist items also get a label and Notion rows a property. EventKit offers no tags, so in Reminders only the list shows the label.
- **Notion.** One database that OpenBean creates, with one row per to-do. The lists are values of a List property.
- **Tasks the user adds.** OpenBean adopts them in lists it created and leaves them alone in the user's existing lists. An adopted task gets an `ob-` id and shows in the Open to-dos note and in the diary of the day it was added, marked with the app it came from. It takes the list's label, or personal when Work and Personal share a list.
- **Ids.** Each item carries its `ob-` id in the notes (Reminders), the description (Todoist) or a property (Notion). The library's to-do record stores each app's own item id beside it.
- **Links.** Each item links to the recording through `openbean://open/<id>`, with the conversation's title and time, and to the conversation note through `obsidian://`. The Obsidian link is left out when no Obsidian vault is connected and is updated after a note is renamed or moved.
- **Deletes.** Deleting an item in a task app cancels the to-do everywhere: `- [-]` in every vault copy, and removed from the other apps. The app can bring it back. When a whole list or many items vanish at once, OpenBean asks before cancelling.
- **First sync.** Open to-dos of the last 14 days, with a button that sends the rest.
- **Private.** To-dos from private conversations go to Reminders by default, and to Todoist or Notion only when the user changes the routing matrix.
- **Due dates.** A date changed in a task app flows back as rewording does, and the latest change wins.
- **Moved items.** An item the user moves to another list stays there, and OpenBean follows it. The label doesn't change.
- **One writer.** Only the device holding the writer lease from [How do the Mac and the iPhone share one vault without overwriting each other?](07-two-writers.md) creates or changes items.

**Facts still to confirm**, each as the first step of its build slice, with a throwaway account or list:

- **Todoist:** whether a completion arrives in the `sync_token` delta as `checked: true`. If not, OpenBean reads `GET /tasks/completed/by_completion_date`.
- **Reminders:** whether the Mac and the iPhone see one item without duplicates. If not, OpenBean matches items by `ob-` id and keeps one.

The third open fact, checklist state in Apple Notes, lapsed when [What does Apple Notes get when nothing can flow back from it?](09-apple-notes.md) dropped that app.
