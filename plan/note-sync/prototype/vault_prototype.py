#!/usr/bin/env python3
# PROTOTYPE, throw away. Answers "What does the vault look like with every layer in place?"
# (plan/note-sync/issues/08-vault-layout.md). Not OpenBean code.
#
#   python3 plan/note-sync/prototype/vault_prototype.py make <out-dir>   writes vault-a and vault-b
#   python3 plan/note-sync/prototype/vault_prototype.py check <vault>    reads a vault back like the planned scanner
#
# Variant A "Compact": one note per conversation with its transcript inside, flat folders, [[wikilinks]].
# Variant B "Layered": dated folders, transcripts as their own notes, relative Markdown links like today's writer.
# Variant C "Chosen": A's flat folders and wikilinks, B's separate transcript notes (the user's picks, 2026-12-21).
# Content is invented. No real recording, person or vault is read.

import hashlib, json, os, re, sys, urllib.parse
from pathlib import Path

# ---------------------------------------------------------------- invented library

TODOS = {
    "ob-7k3f": dict(text="Send Jonas the revised offer", mine=True, owner=None, due="2026-12-19", origin="c1"),
    "ob-2m9q": dict(text="Share the load test results", mine=False, owner="Priya", due=None, origin="c1"),
    "ob-4h8d": dict(text="Tisch für Samstag reservieren", mine=True, owner=None, due=None, origin="c2"),
    "ob-9t1x": dict(text="Preisblatt freigeben", mine=False, owner="Jonas Weber", due="2026-12-22", origin="c3"),
    "ob-5c2w": dict(text="Rezept in der Apotheke abholen", mine=True, owner=None, due=None, origin="c4"),
}

CONVS = [
    dict(id="c1", rid=1797499800, idx=0, day="2026-12-17", start="09:30", end="10:05", label="work", overheard=False,
         title="Weekly sync on the Stadtwerke offer", lang="en", people=["Jonas Weber", "Priya"], projects=["Stadtwerke offer"],
         summary="Jonas, Priya and the wearer went through the open points of the Stadtwerke offer. The price sheet needs a second "
                 "pass, and the load test decides whether the hosting tier stays at M.",
         key_points=["Hosting tier stays at M unless the load test fails (Priya)", "Jonas wants the offer before Friday (Jonas)"],
         decisions=["The offer goes out with a fixed price, not hourly rates"],
         todos=["ob-7k3f", "ob-2m9q"], again=[],
         transcript=[("09:30:12", "A", True, "Okay, let's start with the price sheet."),
                     ("09:30:20", "B", False, "Ich hab die Zahlen von letzter Woche noch mal geprüft. [zögerlich]"),
                     ("09:31:02", "C", False, "The load test runs tonight, I'll share the results tomorrow."),
                     ("09:32:40", "A", True, "Then I'll send you the revised offer by Friday, Jonas. [laughs]")]),
    dict(id="c2", rid=1797499800, idx=1, day="2026-12-17", start="12:40", end="12:55", label="personal", overheard=False,
         title="Mittagessen mit Lena", lang="de", people=["Lena"], projects=[],
         summary="Lena und die Trägerin planen den Samstag. Das Restaurant am Kanal ist gesetzt, wenn ein Tisch frei ist.",
         key_points=["Samstag um 19 Uhr passt beiden (Lena)"], decisions=["Essen am Samstag im Restaurant am Kanal"],
         todos=["ob-4h8d"], again=[],
         transcript=[("12:40:05", "A", True, "Samstag passt mir gut."),
                     ("12:40:11", "B", False, "Dann am Kanal? [fröhlich]"),
                     ("12:41:30", "A", True, "Ich reservier den Tisch.")]),
    dict(id="c3", rid=1797586500, idx=0, day="2026-12-18", start="10:15", end="10:50", label="work", overheard=False,
         title="Abstimmung Angebot Stadtwerke", lang="de", people=["Jonas Weber"], projects=["Stadtwerke offer"],
         summary="Jonas und die Trägerin klären die letzten Punkte. Das Preisblatt geht an Jonas zur Freigabe, das Angebot "
                 "verschiebt sich auf Freitag.",
         key_points=["Freigabe des Preisblatts liegt bei Jonas (Jonas)"], decisions=[],
         todos=["ob-9t1x"], again=["ob-7k3f"],
         transcript=[("10:15:03", "B", False, "Schick mir das Preisblatt, ich geb's bis Dienstag frei."),
                     ("10:15:40", "A", True, "Und das Angebot kommt Freitag, wie besprochen.")]),
    dict(id="c4", rid=1797586500, idx=1, day="2026-12-18", start="18:30", end="19:10", label="private", overheard=False,
         title="Arzttermin", lang="de", people=[], projects=[],
         summary="Kontrolltermin. Alles in Ordnung, ein neues Rezept liegt in der Apotheke.",
         key_points=[], decisions=[], todos=["ob-5c2w"], again=[],
         transcript=[("18:30:00", "A", True, "(private: never written)")]),
    dict(id="c5", rid=1797586500, idx=2, day="2026-12-18", start="20:00", end="20:30", label="personal", overheard=True,
         title="Podcast im Café", lang="de", people=[], projects=[],
         summary="Im Café lief ein Podcast über Stadtplanung. Die Trägerin hat nur zugehört.",
         key_points=["Zwei Städte testen autofreie Innenstädte"], decisions=[], todos=[], again=[],
         transcript=[("20:00:10", "B", False, "Heute geht es um autofreie Innenstädte. [Musik]")]),
]
DAYS = {"2026-12-17": "A planning day: the Stadtwerke offer took shape and Saturday dinner is set.",
        "2026-12-18": "The offer moved to Friday after Jonas asked for the price sheet first."}
DICTATION_NOTE = "2026-12-17 14:00–14:02 was dictation and is cut from every transcript."

# ---------------------------------------------------------------- note model

def h(text, stems):
    """Fingerprint of a section as the user would edit it.

    To-do lines reduce to their id, because ticks and rewording travel per id.
    Links reduce to the target's openbean_id, because a rename rewrites them.
    """
    text = TODO.sub(lambda m: f"- [ ] ^{m.group(3)}", text)
    text = re.sub(r"\[\[([^\]|#]+)", lambda m: "[[@" + stems.get(m.group(1), m.group(1)), text)
    text = re.sub(r"\]\(([^)]+)\)", lambda m: "](@" + stems.get(Path(urllib.parse.unquote(m.group(1))).stem, m.group(1)) + ")", text)
    return hashlib.sha256(text.encode()).hexdigest()[:12]

class Note:
    def __init__(self, path, oid, props):
        self.path, self.oid, self.props, self.parts, self.sections = path, oid, props, [], {}

    def section(self, key, heading, body):
        content = (f"## {heading}\n\n" if heading else "") + f"{body.rstrip()}\n"
        self.sections[key] = content.strip()
        self.parts.append(f"<!-- openbean:{key} -->\n{content}<!-- /openbean -->\n")

    def text(self, line):
        self.parts.append(line.rstrip() + "\n")

    def render(self):
        fm = ["---"] + [f"{k}: {json.dumps(v, ensure_ascii=False)}" for k, v in self.props.items()] + ["---", ""]
        return "\n".join(fm) + "\n".join(self.parts)

class Vault:
    def __init__(self, root, variant):
        self.root, self.v, self.notes = Path(root), variant, []

    # where each note lives
    def conv_path(self, c):
        folder = "Work" if c["label"] == "work" else "Personal"
        name = f"{c['day']} {c['start'].replace(':', '')} {c['title']}.md"
        if self.v in "ac":
            return f"OpenBean/{folder}/{name}"
        y, m, _ = c["day"].split("-")
        return f"OpenBean/{folder}/{y}/{m}/{name}"

    def transcript_path(self, c):
        y, m, _ = c["day"].split("-")
        if self.v == "c":
            return f"OpenBean/Transcripts/{c['day']} {c['start'].replace(':', '')} {c['title']} (transcript).md"
        return f"OpenBean/Transcripts/{y}/{m}/{c['day']} {c['start'].replace(':', '')} {c['title']} (transcript).md"

    def day_path(self, d):
        if self.v in "ac":
            return f"OpenBean/Diary/{d}.md"
        y, m, _ = d.split("-")
        return f"OpenBean/Diary/{y}/{m}/{d}.md"

    def review_path(self, kind, key):
        if self.v in "ac":
            return f"OpenBean/Reviews/{key}.md"
        return f"OpenBean/Reviews/{kind}/{key}.md"

    def person_path(self, n): return f"OpenBean/People/{n}.md"
    def project_path(self, n): return f"OpenBean/Projects/{n}.md"
    def open_path(self): return "OpenBean/Open to-dos.md"

    def link(self, src, dst, label):
        if self.v in "ac":
            return f"[[{Path(dst).stem}|{label}]]"
        rel = os.path.relpath(dst, os.path.dirname(src))
        return f"[{label}]({urllib.parse.quote(rel)})"

    # one to-do line, the same id in every copy
    def todo_line(self, src, tid, again_from=None):
        t = TODOS[tid]
        origin = next(c for c in CONVS if c["id"] == t["origin"])
        who = "" if t["mine"] else f"{t['owner']}: "
        text = f"{who}{t['text']}"
        if again_from:
            text += " (mentioned again, first " + self.link(src, self.conv_path(origin), f"{origin['day']} {origin['start']}") + ")"
        elif src != self.conv_path(origin):
            text += " (" + self.link(src, self.conv_path(origin), f"{origin['day']} {origin['start']}") + ")"
        due = f" 📅 {t['due']}" if t["due"] else ""
        return f"- [ ] {text}{due} ^{tid}"

    def people_line(self, src, c):
        bits = [self.link(src, self.person_path(p), p) for p in c["people"]]
        bits += [self.link(src, self.project_path(p), p) for p in c["projects"]]
        return ", ".join(bits)

    def add(self, note):
        self.notes.append(note)
        return note

    def build(self):
        for c in CONVS:
            self.conversation(c)
        for d in DAYS:
            self.diary(d)
        self.reviews()
        for p in sorted({p for c in CONVS for p in c["people"]}):
            self.person(p)
        for p in sorted({p for c in CONVS for p in c["projects"]}):
            self.project(p)
        self.open_todos()

    def conversation(self, c):
        src = self.conv_path(c)
        props = dict(title=c["title"], type="conversation", date=c["day"], start=c["start"], end=c["end"],
                     label=c["label"], recording_id=c["rid"], conversation=c["idx"], source="openbean",
                     openbean_id=f"{c['rid']}#{c['idx']}", tags=["recording", c["label"]] + (["overheard"] if c["overheard"] else []))
        n = self.add(Note(src, props["openbean_id"], props))
        n.section("links", None, f"[Open in OpenBean](openbean://open/{c['rid']}) · " + self.link(src, self.day_path(c["day"]), f"Diary {c['day']}")
               + (" · " + self.people_line(src, c) if c["people"] or c["projects"] else ""))
        n.section("summary", "Summary", c["summary"])
        if c["key_points"]:
            n.section("key_points", "Key points", "\n".join(f"- {k}" for k in c["key_points"]))
        if c["decisions"]:
            n.section("decisions", "Decisions", "\n".join(f"- {k}" for k in c["decisions"]))
        if not c["overheard"]:
            mine = [t for t in c["todos"] + c["again"] if TODOS[t]["mine"]]
            others = [t for t in c["todos"] + c["again"] if not TODOS[t]["mine"]]
            if mine:
                n.section("my_todos", "My to-dos", "\n".join(self.todo_line(src, t, t in c["again"]) for t in mine))
            if others:
                n.section("other_todos", "Other people's to-dos", "\n".join(self.todo_line(src, t, t in c["again"]) for t in others))
        lines = "\n".join(f"**[{ts[:5]}] {spk}{' ·' if me else ''}** {txt}" for ts, spk, me, txt in c["transcript"])
        if c["label"] == "private":
            body = "Kept in OpenBean because this conversation is private."
        else:
            body = lines + "\n\n*Speakers A, B, C are Astra's anonymous labels. A dot marks the wearer. Brackets are tone cues.*"
        if self.v == "a" or c["label"] == "private":
            n.section("transcript", "Transcript", body)
        else:
            tp = self.transcript_path(c)
            n.section("transcript", "Transcript", self.link(src, tp, "Full transcript"))
            t = self.add(Note(tp, props["openbean_id"] + "/transcript",
                              dict(title=c["title"] + " (transcript)", type="transcript", date=c["day"], label=c["label"],
                                   recording_id=c["rid"], conversation=c["idx"], source="openbean",
                                   openbean_id=props["openbean_id"] + "/transcript", tags=["transcript"])))
            t.section("links", None, self.link(tp, src, "Back to the conversation"))
            t.section("transcript", "Transcript", body)

    def diary(self, d):
        src = self.day_path(d)
        cs = [c for c in CONVS if c["day"] == d]
        n = self.add(Note(src, f"day:{d}", dict(title=d, type="diary", date=d, source="openbean",
                                                openbean_id=f"day:{d}", tags=["diary"])))
        n.section("overview", "Overview", DAYS[d])
        decisions = [f"- {x} ({self.link(src, self.conv_path(c), c['start'])}) `{c['label']}`" for c in cs for x in c["decisions"]]
        if decisions:
            n.section("decisions", "Decisions", "\n".join(decisions))
        mine = [self.todo_line(src, t, t in c["again"]) for c in cs if not c["overheard"] for t in c["todos"] + c["again"] if TODOS[t]["mine"]]
        others = [self.todo_line(src, t, t in c["again"]) for c in cs if not c["overheard"] for t in c["todos"] + c["again"] if not TODOS[t]["mine"]]
        if mine:
            n.section("my_todos", "My to-dos", "\n".join(mine))
        if others:
            n.section("other_todos", "Other people's to-dos", "\n".join(others))
        people = sorted({p for c in cs for p in c["people"]}) and ", ".join(
            self.link(src, self.person_path(p), p) for p in sorted({p for c in cs for p in c["people"]}))
        if people:
            n.section("people", "People", people)
        convs = []
        for c in sorted(cs, key=lambda c: (c["overheard"], c["start"])):
            tag = f"`{c['label']}`" + (" `overheard`" if c["overheard"] else "")
            convs.append(f"### {c['start']}–{c['end']} {c['title']} {tag}\n\n{c['summary']} " + self.link(src, self.conv_path(c), "Open note"))
        n.section("conversations", "Conversations", "\n\n".join(convs))
        if d == "2026-12-17":
            n.section("dictation", None, f"*{DICTATION_NOTE}*")

    def reviews(self):
        specs = [("Weekly", "2026-W51", "Week 51: the Stadtwerke offer dominated work, and Saturday dinner is planned."),
                 ("Monthly", "2026-12", "December so far: one offer in progress, two personal appointments."),
                 ("Yearly", "2026", "2026 so far, from the months: (only December exists in this prototype).")]
        for kind, key, overview in specs:
            src = self.review_path(kind, key)
            n = self.add(Note(src, f"review:{key}", dict(title=key, type=kind.lower(), source="openbean",
                                                          openbean_id=f"review:{key}", tags=["review"])))
            n.section("overview", "Overview", overview)
            if kind == "Weekly":
                n.section("days", "Days", "\n".join(f"- {self.link(src, self.day_path(d), d)}: {DAYS[d]}" for d in DAYS))
            else:
                below = self.review_path("Weekly", "2026-W51") if kind == "Monthly" else self.review_path("Monthly", "2026-12")
                n.section("below", "Built from", f"- {self.link(src, below, Path(below).stem)}")
            n.section("decisions", "Decisions", "\n".join(f"- {x}" for c in CONVS for x in c["decisions"]))
            n.section("open_todos", "Still open at the end of the period",
                      "\n".join(self.todo_line(src, t) for t in TODOS if TODOS[t]["mine"]) + "\n\n" +
                      "\n".join(self.todo_line(src, t) for t in TODOS if not TODOS[t]["mine"]))

    def person(self, p):
        src = self.person_path(p)
        n = self.add(Note(src, f"person:{p}", dict(title=p, type="person", aliases=[], source="openbean",
                                                    openbean_id=f"person:{p}", tags=["person"])))
        cs = [c for c in CONVS if p in c["people"]]
        n.section("conversations", "Conversations",
                  "\n".join(f"- {self.link(src, self.conv_path(c), c['day'] + ' ' + c['title'])} `{c['label']}`" for c in cs))
        theirs = [t for t in TODOS if TODOS[t]["owner"] == p]
        if theirs:
            n.section("their_todos", "Their open to-dos", "\n".join(self.todo_line(src, t) for t in theirs))

    def project(self, p):
        src = self.project_path(p)
        n = self.add(Note(src, f"project:{p}", dict(title=p, type="project", source="openbean",
                                                     openbean_id=f"project:{p}", tags=["project"])))
        cs = [c for c in CONVS if p in c["projects"]]
        n.section("conversations", "Conversations",
                  "\n".join(f"- {self.link(src, self.conv_path(c), c['day'] + ' ' + c['title'])}" for c in cs))
        ids = [t for c in cs for t in c["todos"]]
        n.section("open_todos", "Open to-dos", "\n".join(self.todo_line(src, t) for t in ids))

    def open_todos(self):
        src = self.open_path()
        n = self.add(Note(src, "open-todos", dict(title="Open to-dos", type="todos", source="openbean",
                                                   openbean_id="open-todos", tags=["todos"])))
        n.section("my_todos", "My to-dos", "\n".join(self.todo_line(src, t) for t in TODOS if TODOS[t]["mine"]))
        by = {}
        for t in TODOS:
            if not TODOS[t]["mine"]:
                by.setdefault(TODOS[t]["owner"], []).append(t)
        n.section("other_todos", "Waiting for",
                  "\n\n".join(f"### {self.link(src, self.person_path(o), o)}\n\n" + "\n".join(self.todo_line(src, t) for t in ts)
                              for o, ts in by.items()))

    def write(self):
        manifest, stems = {}, {Path(n.path).stem: n.oid for n in self.notes}
        for n in self.notes:
            p = self.root / n.path
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(n.render())
            manifest[n.oid] = dict(path=n.path, props=n.props, sections={k: h(v, stems) for k, v in n.sections.items()})
        todos = {tid: dict(text=t["text"], done=False) for tid, t in TODOS.items()}
        (self.root / ".openbean").mkdir(exist_ok=True)
        (self.root / ".openbean" / "manifest.json").write_text(json.dumps(dict(notes=manifest, todos=todos), ensure_ascii=False, indent=1))
        (self.root / "PROTOTYPE - read me.md").write_text(README.replace("{variant}", self.v.upper()))

README = """# Vault prototype, variant {variant}

Throwaway. Invented content, no real recordings. Delete the folder when done.

Try these, then run `python3 plan/note-sync/prototype/vault_prototype.py check <this folder>`:

1. Tick a to-do in a diary, then check whether the scanner sees the same id ticked in its other copies.
2. Edit the text of a Summary section. Add a line above and below an OpenBean section.
3. Delete the `<!-- /openbean -->` line of one section.
4. Rename a conversation note's file, change its `title` property, and move a note from Work to Personal.
5. Add `#private` to a note, and add your own paragraph between two sections.
6. Reword a to-do, and delete one note.
"""

# ---------------------------------------------------------------- read back

# A section's body never spans another opening marker, so a lost closing line breaks only its own section.
MARK = re.compile(r"<!-- openbean:(\S+) -->\n((?:(?!<!-- openbean:).)*?)\n<!-- /openbean -->", re.S)
OPEN = re.compile(r"<!-- openbean:(\S+) -->")
TODO = re.compile(r"^\s*- \[(.)\] (.*?)(?: 📅 \d{4}-\d{2}-\d{2})? \^(ob-[a-z0-9]+)\s*$", re.M)

def props_of(text):
    # Reads the YAML Obsidian writes back too: block lists and unquoted scalars.
    m = re.match(r"---\n(.*?)\n---\n", text, re.S)
    out, last = {}, None
    for line in (m.group(1).splitlines() if m else []):
        item = re.match(r"\s*- (.*)", line)
        if item and last:
            out[last].append(scalar(item.group(1)))
            continue
        k, _, v = line.partition(":")
        last = k.strip()
        out[last] = scalar(v.strip()) if v.strip() else []
    return out

def scalar(v):
    try:
        return json.loads(v)
    except Exception:
        return v[1:-1].replace("''", "'") if v[:1] == v[-1:] == "'" else v

def check(root):
    root = Path(root)
    man = json.loads((root / ".openbean" / "manifest.json").read_text())
    seen, ticks = {}, {}
    files = [p for p in sorted(root.rglob("*.md")) if not p.name.startswith("PROTOTYPE") and "/." not in str(p.relative_to(root.parent))]
    stems = {Path(n["path"]).stem: oid for oid, n in man["notes"].items()}
    stems |= {p.stem: props_of(p.read_text()).get("openbean_id") for p in files if props_of(p.read_text()).get("openbean_id")}
    for p in files:
        text = p.read_text()
        pr = props_of(text)
        oid = pr.get("openbean_id")
        rel = str(p.relative_to(root))
        if not oid or oid not in man["notes"]:
            continue
        seen[oid] = rel
        want = man["notes"][oid]
        rows = []
        if rel != want["path"]:
            rows.append(f"moved or renamed (was {want['path']})")
            folder = {"Work": "work", "Personal": "personal"}.get(rel.split("/")[1])
            if folder and pr.get("label") in ("work", "personal") and folder != pr.get("label"):
                rows.append(f"label would become {folder}")
        for k, v in want["props"].items():
            if k not in pr:
                rows.append(f"property {k} LOST")
            elif pr[k] != v:
                rows.append(f"property {k} changed: {v!r} -> {pr[k]!r}")
        if pr.get("label") != "private" and ("private" in (pr.get("tags") or []) or "#private" in text):
            rows.append("private tag found: label would become private")
        found = {k: h(body.strip(), stems) for k, body in MARK.findall(text)}
        for k, hv in want["sections"].items():
            if k in found:
                rows.append(f"{k}: {'untouched' if found[k] == hv else 'EDITED, user version wins'}")
            elif f"<!-- openbean:{k} -->" in text:
                rows.append(f"{k}: closing marker missing, section now belongs to the user")
            else:
                rows.append(f"{k}: markers gone, section belongs to the user")
        stray = [k for k in OPEN.findall(text) if k not in want["sections"]]
        if stray:
            rows.append(f"unknown markers: {stray}")
        outside = MARK.sub("", text.split("---\n", 2)[-1]).strip()
        if outside:
            rows.append(f"user text outside sections: {len(outside.splitlines())} lines (kept)")
        for state, body, tid in TODO.findall(text):
            ticks.setdefault(tid, []).append((rel, state != " ", body))
        print(f"\n{rel}\n  " + "\n  ".join(rows))
    for oid, want in man["notes"].items():
        if oid not in seen:
            print(f"\nDELETED: {want['path']} ({oid}), stays deleted")
    print("\nTo-dos by id")
    for tid, want in man["todos"].items():
        copies = ticks.get(tid, [])
        done = sum(1 for _, d, _ in copies if d)
        texts = {b for _, _, b in copies}
        state = "done everywhere" if copies and done == len(copies) else f"ticked in {done} of {len(copies)} copies" if done else "open"
        reword = " · REWORDED in a copy" if any(want["text"] not in b for b in texts) else ""
        print(f"  ^{tid} {want['text']!r}: {state}{reword}" + ("" if copies else " · id NOT FOUND in any note"))

if __name__ == "__main__":
    cmd, arg = sys.argv[1], sys.argv[2]
    if cmd == "make":
        for v in (sys.argv[3] if len(sys.argv) > 3 else "abc"):
            vault = Vault(Path(arg) / f"vault-{v}", v)
            vault.build()
            vault.write()
            print(f"wrote {vault.root} ({len(vault.notes)} notes)")
    else:
        check(arg)
