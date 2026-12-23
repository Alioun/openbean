# What do Settings and the rules file look like?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: [How do people and projects get their notes, and how do spellings merge?](13-people-projects.md), [Where do place and calendar rules get their data?](14-place-calendar.md)
Sources: Not yet specified on the map, graduated on 2026-12-23

## Question

Decide the presets, which choices sit in Settings and which only in the rules file, the file's format, location and schema for the routing matrix, rule conditions, rollup switches, to-do caps and task app lists, how a mistake in the file is reported, and what happens when Settings and the file disagree. The matrix and conditions come from [Which privacy layers exist, and how does the user route each one?](06-privacy-model.md).

## Resolution

Settled with the user on 2026-12-23.

- **File.** `rules.yaml` in the library mirror folder, so the Mac and the iPhone follow the same rules and nothing private lands in the vault. Without a mirror it sits beside the word list.
- **Precedence.** The file overrides Settings. Settings shows such a switch as set by the rules file and links to the line. The app never rewrites the file.
- **Settings.** Presets, the layer and rollup switches, to-do caps, task app lists, the routing matrix as a grid, and a rule builder with one or more conditions and one label. Combined conditions, exceptions and rarer options are only in the file.
- **Presets.** Each fills the routing matrix as a starting point. New users start on Standard.
  - **Standard:** the defaults from [Which privacy layers exist, and how does the user route each one?](06-privacy-model.md) and the later tickets.
  - **Careful:** private conversations stay out of the vault and the task apps entirely, and no transcript is written for any label.
  - **Minimal:** only the diary and to-dos.
- **Conditions.** Weekday and time of day, keywords, people, calendar events and named places, with the data from [How do people and projects get their notes, and how do spellings merge?](13-people-projects.md) and [Where do place and calendar rules get their data?](14-place-calendar.md).
- **Effects.** A rule can set a label, link a project, change the routing of one part or destination, skip a conversation entirely, or choose a task list. A skipped conversation gets no note, diary line or to-dos and stays in OpenBean.
- **Clashes.** The most private label wins: private, then personal, then work. The order of rules never matters, and the file can mark an exception. When routing effects clash, the one that shares less wins. A label the user set by hand beats every rule.
- **Changes.** A new or changed rule applies from then on. The app shows how many older conversations it would change and applies it to them when the user says so.
- **Mistakes.** The last version that worked stays active, and the app shows the line and the problem. With no earlier version, new notes wait.

**Shape of the file.** The build may refine names, not meaning:

```yaml
version: 1
preset: standard
routing:
  private:
    summary: { obsidian: false }
    todos: { todoist: true }
rules:
  - name: Office hours
    when: { days: [mon, tue, wed, thu, fri], from: "09:00", to: "17:00" }
    set: { label: work }
  - name: Doctor
    when: { place: Praxis }
    set: { label: private }
  - name: Stadtwerke
    when: { all: [{ person: Priya }, { keyword: offer }] }
    unless: { calendar: Family }
    set: { project: Stadtwerke offer, task_list: Offers }
```
