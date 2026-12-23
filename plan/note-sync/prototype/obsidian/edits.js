(async () => {
  const log = [];
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const f = (p) => {
    const file = app.vault.getAbstractFileByPath(p);
    if (!file) throw new Error("missing " + p);
    return file;
  };
  app.vault.setConfig("alwaysUpdateLinks", true);
  app.vault.setConfig("trashOption", "local");

  // Edits typed in Obsidian's editor, one line at a time.
  async function inEditor(path, edit) {
    const leaf = app.workspace.getLeaf(false);
    await leaf.openFile(f(path));
    const ed = leaf.view.editor;
    edit(ed, (needle) => {
      for (let i = 0; i < ed.lineCount(); i++) if (ed.getLine(i).includes(needle)) return i;
      throw new Error(`no line with ${needle} in ${path}`);
    });
    await leaf.view.save();
  }
  const setLine = (ed, i, text) => ed.replaceRange(text, { line: i, ch: 0 }, { line: i, ch: ed.getLine(i).length });
  const insertBefore = (ed, i, text) => ed.replaceRange(text + "\n", { line: i, ch: 0 });
  const deleteLine = (ed, i) => ed.replaceRange("", { line: i, ch: 0 }, { line: i + 1, ch: 0 });

  // 1. Tick a to-do in a diary.
  await inEditor("OpenBean/Diary/2026-12-17.md", (ed, at) => {
    const i = at("^ob-4h8d");
    setLine(ed, i, ed.getLine(i).replace("- [ ]", "- [x]"));
  });
  log.push("1 ticked ob-4h8d in Diary/2026-12-17");

  // 2. Edit a summary, add a line above and below that section.
  const weekly = "OpenBean/Work/2026-12-17 0930 Weekly sync on the Stadtwerke offer.md";
  await inEditor(weekly, (ed, at) => {
    const s = at("<!-- openbean:summary -->");
    let body = s + 1;
    while (!ed.getLine(body).trim() || ed.getLine(body).startsWith("#")) body++;
    setLine(ed, body, ed.getLine(body) + " My own note: Jonas sounded unsure about the price.");
    insertBefore(ed, at("<!-- openbean:summary -->"), "Line I added above the summary.");
    let end = s + 1;
    while (!ed.getLine(end).startsWith("<!-- /openbean")) end++;
    ed.replaceRange("\nLine I added below the summary.", { line: end, ch: ed.getLine(end).length });
  });
  log.push("2 edited summary, added lines around it in Weekly sync");

  // 3. Delete a closing marker.
  const lunch = "OpenBean/Personal/2026-12-17 1240 Mittagessen mit Lena.md";
  await inEditor(lunch, (ed, at) => {
    let i = at("<!-- openbean:key_points -->");
    while (!ed.getLine(i).startsWith("<!-- /openbean")) i++;
    deleteLine(ed, i);
  });
  log.push("3 deleted key_points closing marker in Mittagessen");

  // 4. Rename a file, change its title property, move another note from Work to Personal.
  const abst = "OpenBean/Work/2026-12-18 1015 Abstimmung Angebot Stadtwerke.md";
  const renamed = "OpenBean/Work/2026-12-18 Preisblatt mit Jonas.md";
  await app.fileManager.renameFile(f(abst), renamed);
  await app.fileManager.processFrontMatter(f(renamed), (fm) => { fm.title = "Preisblatt mit Jonas"; });
  const moved = "OpenBean/Personal/2026-12-17 0930 Weekly sync on the Stadtwerke offer.md";
  await app.fileManager.renameFile(f(weekly), moved);
  log.push("4 renamed Abstimmung, set its title, moved Weekly sync to Personal");

  // 5. Add #private through the property writer, and a paragraph between two sections.
  const podcast = "OpenBean/Personal/2026-12-18 2000 Podcast im Café.md";
  await app.fileManager.processFrontMatter(f(podcast), (fm) => { fm.tags = [...(fm.tags || []), "private"]; });
  await inEditor("OpenBean/Diary/2026-12-18.md", (ed, at) => {
    insertBefore(ed, at("<!-- openbean:my_todos -->"), "My own paragraph between two sections.\n");
  });
  log.push("5 tagged Podcast private, added a paragraph in Diary/2026-12-18");

  // 6. Reword a to-do, delete a note.
  await inEditor("OpenBean/People/Jonas Weber.md", (ed, at) => {
    const i = at("^ob-9t1x");
    setLine(ed, i, ed.getLine(i).replace("Preisblatt freigeben", "Preisblatt bis Freitag freigeben"));
  });
  await app.fileManager.trashFile(f("OpenBean/Reviews/2026.md"));
  log.push("6 reworded ob-9t1x in Jonas Weber, trashed Reviews/2026");

  await sleep(2500);

  // What Obsidian itself parsed from a marked note.
  const c = app.metadataCache.getFileCache(f(renamed));
  log.push({
    obsidian_sees: {
      headings: (c.headings || []).map((h) => h.heading),
      block_ids: Object.keys(c.blocks || {}),
      tasks: (c.listItems || []).filter((l) => l.task !== undefined).length,
      frontmatter: c.frontmatter,
    },
  });
  return log;
})();
