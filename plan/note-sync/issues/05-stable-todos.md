# What makes a to-do the same to-do across conversations, days and apps?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: [How can OpenBean write Obsidian notes it can read back safely?](01-obsidian-round-trip.md), [Where do titles, to-dos, people and notes live in OpenBean today?](03-codebase-today.md)
Sources: charting of the note sync map, 2026-12-18

## Question

Decide the to-do's id and where it is written, the rule that matches a new mention to an open to-do (over the open to-dos of the last 14 days, as charting proposed), which side owns the done state, how my to-dos and other people's to-dos stay apart, and where each to-do appears: diary, conversation note, person note, project note, rollups.

## Resolution

Settled with the user on 2026-12-21.

- **Id.** A trailing block id ends the line: `- [ ] Send Wang the offer 📅 2026-12-24 ^ob-7k3f`. Tasks and Dataview both read it.
- **Matching.** The conversation summarizer gets the open to-dos of the last 14 days with their ids and returns an existing id or a new to-do. Code checks that a returned id exists. It needs no extra request.
- **Copies.** Every note that shows a to-do has a normal checkbox line with the same id. Ticking any copy ticks all of them on the next scan.
- **Where it shows.** Its conversation note, that day's diary, the owner's person note for other people's to-dos, a linked project note, the rollups with what is open at the period's end, and one standing Open to-dos note, with my to-dos first and other people's by person.
- **Re-mentions.** A later conversation note and its day's diary get a copy marked as mentioned again, linking to where the to-do started.
- **Done state.** The latest tick or reopen wins, from the vault, the Mac, the iPhone or a task app.
- **Rewording.** New wording from anywhere becomes the to-do's text, and every copy and app takes it on the next write.
- **Deadlines.** `📅 yyyy-mm-dd` before the id, only when a date is said, resolved against the conversation's day. Task apps use it as the due date.
- **Task apps.** My to-dos go to the main list. Other people's go to a separate list, named "Waiting for" by default and renamable in the rules file, with the owner's name in the text.
- **Caps.** The per-conversation and per-day caps become one setting with an unlimited option, unlimited by default.
- **Stale.** A to-do stays open until someone ticks it. After 14 days it drops out of matching, so a later mention becomes a new to-do.
- **Migration.** Today's tick files, keyed by text per recording on the Mac and per day on the iPhone, give way to one to-do record keyed by id. Existing ticks move over by text once.
