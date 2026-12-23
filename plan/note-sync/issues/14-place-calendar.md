# Where do place and calendar rules get their data?

Status: resolved
Type: HITL, grilling
Labels: wayfinder:grilling
Part of: [Note sync](../map.md)
Blocked by: None
Sources: Not yet specified on the map, graduated on 2026-12-23

## Question

[Which privacy layers exist, and how does the user route each one?](06-privacy-model.md) allows rules on place and calendar events. OpenBean records no location and reads no calendar today. Decide which device captures the place and when, how precisely and for how long it is stored, which calendars are read and how an event is matched to a conversation, when each permission is asked for, and what a rule does when the data is missing.

## Resolution

Settled with the user on 2026-12-23.

- **Place source.** The iPhone, for places the user names, such as Home or Office. It records only when it enters or leaves one. OpenBean stores the place name and the times, never the coordinates of a route. This needs the "Always" location permission. The Mac gets the data through the library mirror, so place rules need the iPhone app and the mirror.
- **Place in notes.** A conversation note gets a `place` property. Place is one more part in the routing matrix, so it can be left out per label and destination.
- **Calendar source.** Only calendars the user picks. An event belongs to a conversation when their times overlap.
- **Calendar use.** Rules match the calendar, the event title or an attendee. The conversation note shows the event's name. The summarizer gets the title and attendees to improve titles and name spelling, which sends them to the chosen LLM service. Event details of a conversation already marked private never go to a cloud LLM.
- **Permissions.** OpenBean asks for location when the user adds the first place, and for calendar access when the user picks the first calendar.
- **Missing data.** When a rule that sets private depends on a place or an event and its data isn't there yet, nothing goes to a cloud service until the data arrives or the user taps "process anyway". Processing on the device continues.

For the build to check first: how many places iOS lets one app monitor, and how late an enter or leave event can arrive.
