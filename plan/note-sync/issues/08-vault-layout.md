# What does the vault look like with every layer in place?

Status: resolved
Type: HITL, prototype
Labels: wayfinder:prototype
Part of: [Note sync](../map.md)
Blocked by: [How does a note mark what OpenBean owns and what the user edited?](04-section-markers.md), [What makes a to-do the same to-do across conversations, days and apps?](05-stable-todos.md), [Which privacy layers exist, and how does the user route each one?](06-privacy-model.md)
Sources: charting of the note sync map, 2026-12-18

## Question

Generate a throwaway vault from the app's demo data with the depth, privacy, time, people and project layers, and open it in Obsidian. Decide the folder tree, file names, links between layers, and what each note holds, before the spec fixes them.

Also check on the demo vault whether Obsidian keeps properties, block ids and comments when the user edits around them, which [How can OpenBean write Obsidian notes it can read back safely?](01-obsidian-round-trip.md) found undocumented.

Test the HTML comment markers from [How does a note mark what OpenBean owns and what the user edited?](04-section-markers.md) and the `recording_id` property the same way: edits inside, above and below a section, a moved note and a renamed file.

## Progress

2026-12-21: the generator `vault_prototype.py` wrote three throwaway vaults with invented content to `~/Documents/OpenBean vault prototype/`. The script stays out of this branch and goes to a prototype branch when the ticket resolves. Picks so far: A's flat folders, B's separate transcript notes, and per-destination links (wikilinks for Obsidian, relative Markdown links for the plain Markdown folder). Vault C combines them. The anchor-survival edits are still to run.

2026-12-23: the six read-me edits ran in a separate Obsidian 1.15.1 instance with its own settings folder, through Obsidian's own editor, link-updating rename, property writer and local trash. The user's Obsidian setup stayed untouched.

## Resolution

Prototype on branch [`prototype/vault-layout`](https://github.com/Alioun/openbean/tree/prototype/vault-layout) (commit `b1308ec`): `vault_prototype.py` makes and checks the vaults, and `obsidian/` drives the edits.

**Layout.** One `OpenBean/` folder in the vault with flat `Work/`, `Personal/`, `Diary/`, `People/`, `Projects/`, `Reviews/` and `Transcripts/` folders and one `Open to-dos.md`. A conversation note is named `yyyy-mm-dd hhmm Title.md`, and its transcript is a separate note in `Transcripts/` named after it with ` (transcript)`. A private conversation's note holds no transcript, only a line that OpenBean keeps it. Links are wikilinks with a label in Obsidian, and relative Markdown links in the plain Markdown folder. Each note has the properties `title`, `type`, `date`, `label`, `recording_id`, `conversation`, `source`, `openbean_id` and `tags`, and every OpenBean line sits inside a marked section, including the links line.

**What survived Obsidian.** Section markers, `^ob-` ids, 📅 dates and every property came through every edit. Obsidian hides the markers, reads the headings inside them, and lists the ids as block ids and the lines as tasks. A tick, a reword, lines added around a section, a moved file, a renamed file, a changed title, a `private` tag and a deleted note each read back as what the user did.

**Rules the build takes from it:**

- A section's fingerprint reduces each to-do line to its id and each link to its target's `openbean_id`. Ticks and rewording travel per to-do id, and a rename makes Obsidian rewrite links in every note that points to it, 9 notes in this vault. Without this, both would freeze untouched sections.
- A section never spans another opening marker. A deleted closing line then breaks only its own section.
- Obsidian's property writer rewrites the whole frontmatter in block style with unquoted values, such as `start: 10:15` and `openbean_id: 1797586500#0`. The reader parses YAML 1.2 and reads those as strings, because YAML 1.1 reads `10:15` as the number 615.
- A move between `Work/` and `Personal/` reads back as a label change, and a `private` tag on a note labelled otherwise as a private mark.
- Obsidian moves a trashed note to the system or vault trash, which the scanner skips, so the note counts as deleted.

The user still edits by hand in Obsidian for the spec's acceptance test. This run used Obsidian's code paths, and a person clicking may differ in details such as the checkbox in reading view.
