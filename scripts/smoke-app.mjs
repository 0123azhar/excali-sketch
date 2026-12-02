import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import os from "node:os";
import path from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as sleep } from "node:timers/promises";

if (!process.argv[2]) throw new Error("Usage: node scripts/smoke-app.mjs </path/to/Excalidraw Local.app>");
const app = path.resolve(process.argv[2]);
const chromePath = process.env.CHROME_BINARY ??
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const scratch = await mkdtemp(path.join(os.tmpdir(), "excalidraw-local-smoke-"));
const children = [];
let ws;

function start(command, args) {
  const child = spawn(command, args, { stdio: ["pipe", "pipe", "pipe"] });
  child.on("error", console.error);
  child.stderr.on("data", (data) => { child.log = ((child.log ?? "") + data).slice(-8000); });
  children.push(child);
  return child;
}

async function retry(description, operation, attempts = 100) {
  for (let step = 0; step < attempts; step++) {
    try {
      const value = await operation();
      if (value) return value;
    } catch {}
    await sleep(150);
  }
  throw new Error("Timed out waiting for " + description);
}

async function availablePort() {
  const socket = createServer();
  await new Promise((resolve, reject) => {
    socket.once("error", reject);
    socket.listen(0, "127.0.0.1", resolve);
  });
  const { port } = socket.address();
  await new Promise((resolve, reject) => socket.close((error) => error ? reject(error) : resolve()));
  return port;
}

async function get(url) {
  return fetch(url, { signal: AbortSignal.timeout(1500) }).then((response) => {
    assert(response.ok, "Unexpected HTTP status " + response.status);
    return response.json();
  });
}

function rpc(send, listen) {
  const pending = new Map();
  let nextID = 0;
  listen((message) => {
    const action = pending.get(message.id);
    if (!action) return;
    pending.delete(message.id);
    if (message.error) action.reject(new Error(JSON.stringify(message.error)));
    else action.resolve(message.result);
  });
  return (method, params = {}) => {
    const id = ++nextID;
    return new Promise((resolve, reject) => {
      const timeout = setTimeout(() => {
        pending.delete(id);
        reject(new Error("Timed out waiting for " + method));
      }, 5000);
      pending.set(id, {
        resolve: (value) => { clearTimeout(timeout); resolve(value); },
        reject: (error) => { clearTimeout(timeout); reject(error); }
      });
      send({ id, method, params });
    });
  };
}

try {
  const port = await availablePort();
  const origin = "http://127.0.0.1:" + port;
  await writeFile(path.join(scratch, "settings.json"), JSON.stringify({ port, startOnLaunch: true }));
  const contents = path.join(app, "Contents");
  start(path.join(contents, "MacOS/ExcalidrawLocal"), ["--data-dir", scratch]);
  await retry("the installed app’s editor", () => get(origin + "/healthz"), 500);

  const helper = start(path.join(contents, "Helpers/excalidraw-mcp"), ["--data-dir", scratch]);
  const sendMCP = (value) => helper.stdin.write(JSON.stringify({ jsonrpc: "2.0", ...value }) + "\n");
  const call = rpc(sendMCP, (receive) => {
    createInterface({ input: helper.stdout }).on("line", (line) => receive(JSON.parse(line)));
  });
  const initialized = await call("initialize", {
    protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "local-smoke", version: "1" }
  });
  assert.equal(initialized.protocolVersion, "2025-11-25");
  sendMCP({ method: "notifications/initialized" });
  const tools = await call("tools/list");
  assert.equal(tools.tools.length, 12);
  assert(tools.tools.some((entry) => entry.name === "create_c4_model"));
  const tool = async (name, args = {}) => {
    const result = await call("tools/call", { name, arguments: args });
    assert.equal(result.isError, false, result.content[0]?.text);
    return JSON.parse(result.content[0].text);
  };
  assert.equal((await tool("get_server_status")).running, true);
  const diagram = await tool("create_diagram", {
    title: "Smoke-test flow",
    nodes: [{ id: "request", label: "Request" }, { id: "response", label: "Response", shape: "ellipse" }],
    edges: [{ from: "request", to: "response", label: "Process" }]
  });
  assert.equal(diagram.elementCount, 6);
  assert.equal((await tool("list_diagrams")).diagrams[0].id, diagram.id);
  const rendered = await call("tools/call", { name: "render_diagram", arguments: { id: diagram.id, maxSize: 400 } });
  assert.equal(rendered.isError, false, rendered.content.at(-1)?.text);
  assert.equal(rendered.content[0].type, "image");
  assert.equal(rendered.content[0].mimeType, "image/png");
  assert.deepEqual(JSON.parse(rendered.content[1].text).warnings, []);
  assert.equal((await tool("get_diagram", { id: diagram.id })).scene.elements.length, 6);

  const example = JSON.parse(await readFile(new URL("../Examples/swilchain-studio.c4.json", import.meta.url), "utf8"));
  const model = await tool("create_c4_model", example);
  assert.deepEqual(model.views.map(view => view.level), ["context", "container", "component", "code"]);
  assert.deepEqual(model.warnings ?? [], []);
  const detail = model.views.at(-1);
  const codeRender = await call("tools/call", { name: "render_diagram", arguments: { id: model.id, frameId: detail.frameId, maxSize: 600 } });
  assert.equal(codeRender.content[0].mimeType, "image/png");

  const profile = path.join(scratch, "Chrome");
  start(chromePath, [
    "--headless", "--remote-debugging-port=0", "--no-first-run", "--no-default-browser-check",
    "--disable-background-networking", "--use-mock-keychain", "--window-size=1140,800",
    "--user-data-dir=" + profile, "about:blank"
  ]);
  const devtools = await retry("Chrome DevTools", () => readFile(path.join(profile, "DevToolsActivePort"), "utf8"));
  const targets = await get("http://127.0.0.1:" + devtools.split("\n")[0] + "/json/list");
  const target = targets.find((entry) => entry.type === "page");
  assert(target, "No browser page was available");
  ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener("open", resolve, { once: true });
    ws.addEventListener("error", reject, { once: true });
  });
  const exceptions = [];
  const devtoolsCall = rpc((message) => ws.send(JSON.stringify(message)), (receive) => {
    ws.addEventListener("message", (event) => {
      const message = JSON.parse(event.data);
      if (message.method === "Runtime.exceptionThrown") {
        const details = message.params.exceptionDetails;
        exceptions.push(details.exception?.description ?? details.text);
      }
      receive(message);
    });
  });
  await devtoolsCall("Runtime.enable");
  await devtoolsCall("Page.navigate", { url: diagram.editorURL });
  async function evaluate(expression) {
    const result = await devtoolsCall("Runtime.evaluate", { expression, returnByValue: true });
    assert(!result.exceptionDetails, result.exceptionDetails?.text);
    return result.result.value;
  }
  await retry("the editable Excalidraw canvas", () => evaluate(
    "document.querySelector('.excalidraw canvas') && document.querySelector('#scene-title')?.value === 'Smoke-test flow' && !document.querySelector('button[type=submit]').disabled"
  ));
  await evaluate(`(() => {
    const field = document.querySelector('#scene-title');
    const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    setValue.call(field, 'Updated in Chrome');
    field.dispatchEvent(new Event('input', { bubbles: true }));
    document.querySelector('button[type=submit]').click();
  })()`);
  await retry("the updated MCP record", async () => {
    const current = await tool("get_diagram", { id: diagram.id });
    return current.title === "Updated in Chrome" && current.scene.elements.length === 6;
  });
  await devtoolsCall("Page.navigate", { url: detail.editorURL });
  await retry("the editable C4 code view", () => evaluate(
    "document.querySelector('.excalidraw canvas') && document.querySelector('#scene-title')?.value === 'azarga Studio · workflow execution' && !document.querySelector('button[type=submit]').disabled"
      + ` && document.documentElement.dataset.focusedElement === ${JSON.stringify(detail.frameId)}`
  ));
  await evaluate("document.querySelector('button[type=submit]').click()");
  await retry("C4 frames and links saved by the browser", async () => {
    const saved = await tool("get_diagram", { id: model.id });
    return saved.revision !== model.revision && saved.scene.elements.filter(e => e.type === "frame").length === 4
      && saved.scene.elements.some(e => e.customData?.c4Target === detail.frameId && e.link === detail.editorURL);
  });
  assert.deepEqual(exceptions, []);
  console.log("Packaged app, loopback editor, MCP handshake, and browser-to-MCP save passed.");
} catch (error) {
  for (const child of children) {
    if (child.exitCode !== null || child.signalCode !== null) {
      console.error(child.spawnfile, "exited", child.exitCode ?? child.signalCode);
    }
    if (child.log) console.error(child.log);
  }
  throw error;
} finally {
  ws?.close();
  for (const child of children.reverse()) child.kill();
  await rm(scratch, { recursive: true, force: true, maxRetries: 3 });
}
