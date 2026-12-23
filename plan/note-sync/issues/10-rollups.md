# What does each rollup hold, and what does it cost to write?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: None
Sources: Not yet specified on the map, graduated by [What makes a to-do the same to-do across conversations, days and apps?](05-stable-todos.md)

## Question

Week, month and year notes are each switchable and show the to-dos still open at the period's end. Decide what else each one holds, whether it is built from the level below or from conversations, when it is written and rewritten, how personal and work lines and overheard conversations appear, and how many LLM requests each costs on a local model and a cloud one.

## Resolution

Settled with the user on 2026-12-23.

- **Levels.** Week, month and year, each with its own switch. Weeks run Monday to Sunday and are named by ISO week, such as `2026-W51`.
- **Two notes per period.** `Reviews/2026-W51 Work.md` and `Reviews/2026-W51 Personal.md` sit side by side in the flat Reviews folder. Private conversations feed the Personal note, each line tagged private, and the routing matrix can still drop them. Overheard conversations stay out of rollups. This replaces "rollups hold both labels" from [Which privacy layers exist, and how does the user route each one?](06-privacy-model.md).
- **Contents.** An overview, decisions, highlights, to-dos done in the period, to-dos still open at its end, the people and projects that came up with counts and links, and links to the level below.
- **Source.** Each note reads the conversation summaries of its period and label, and the user's edited summaries where they exist. Input that doesn't fit one request goes through the diary's group-and-merge path (`DiaryWriter.swift:246`).
- **Running version.** The note exists while its period runs, with `status: running`. After each new diary, an update reads only the conversations added since the last update plus the current version: about 1 request a day per level.
- **Final version.** The first run after the period ends rebuilds the note once from all its conversations and sets `status: final`.
- **Late changes.** A late recording, an edited summary or a tick in a finished period rewrites the week and month finals on the next run. The year's rebuild is offered in the app first. Sections the user edited stay, per [How does a note mark what OpenBean owns and what the user edited?](04-section-markers.md).

**Cost**, assuming about 5 conversations a day at about 500 tokens of summary each. Running versions cost about 3 requests a day. A final week takes 1 request on a cloud model or 2 to 3 groups plus a merge on a local model with about 16k of context. A final month takes 1 cloud request or about 6 groups plus a merge. A final year takes about 6 groups plus a merge in the cloud, or about 60 groups plus merges locally. Splitting work and personal roughly doubles the request count while both labels are in use, with smaller inputs per request.
