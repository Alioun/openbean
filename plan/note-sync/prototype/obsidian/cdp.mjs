// Runs a JS file inside the Obsidian page over the DevTools protocol and prints the result.
import { readFileSync } from "node:fs";
const [port, file] = process.argv.slice(2);
const targets = await (await fetch(`http://localhost:${port}/json/list`)).json();
const page = targets.find((t) => t.type === "page");
const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener("open", r));
ws.send(JSON.stringify({
  id: 1,
  method: "Runtime.evaluate",
  params: { expression: readFileSync(file, "utf8"), awaitPromise: true, returnByValue: true },
}));
ws.addEventListener("message", (e) => {
  const m = JSON.parse(e.data);
  if (m.id !== 1) return;
  const r = m.result;
  console.log(r.exceptionDetails ? "ERROR " + JSON.stringify(r.exceptionDetails, null, 1) : JSON.stringify(r.result.value, null, 1));
  ws.close();
});
