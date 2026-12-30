// The backend runs as the core module phi_monero_wallet_ui_backend ("backend": "module"):
// it is loaded and restricted to this app, it reaches phi_monero_wallet_backend, and the
// view shows what it answers. Run with `nix run .#ui-tests`.
import { readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

const APP = "phi_monero_wallet_ui";
const BACKEND = `${APP}_backend`;

function sessionLog() {
  const logs = join(process.env.BASECAMP_TEST_USER_DIR, "logs");
  const file = readdirSync(logs).filter((f) => /^basecamp_.*\.log$/.test(f)).sort().pop();
  if (!file) throw new Error(`no session log in ${logs}`);
  return readFileSync(join(logs, file), "utf8");
}

// Evaluated in the context of the object, so the view's ids resolve.
async function evalOn(app, objectName, expression) {
  const match = ((await app.findByProperty("objectName", objectName)).matches ?? [])[0];
  if (!match) throw new Error(`no ${objectName}`);
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}

test("backend module: the view shows the backend's answer from phi_monero_wallet_backend", async (app) => {
  let v;
  await app.waitFor(async () => {
    v = await evalOn(app, "moneroWalletRoot", "root.backend.networksJson");
    if (!(v && v !== "{}")) throw new Error(`root.backend.networksJson: ${v}`);
  }, { timeout: 60000, interval: 500, description: "the backend to reach phi_monero_wallet_backend" });
});

// phi_monero_wallet_backend's custodian is this backend, not the view: Node's first Save is a
// custodian call (set_tor_use), refused as "not authorized" to any other caller.
test("backend module: phi_monero_wallet_backend takes the backend's custodian calls", async (app) => {
  await app.waitFor(async () => {
    if (await evalOn(app, "moneroWalletRoot", "root.nodeSetupNeeded") !== true) throw new Error("Node is not waiting to be saved");
  }, { timeout: 60000, interval: 500, description: "a fresh profile's first-run Node choice" });
  await evalOn(app, "moneroWalletRoot", "root.saveNodeSetup()");
  await app.waitFor(async () => {
    const s = await evalOn(app, "moneroWalletRoot",
      "JSON.stringify({ note: root.nodeSetupNote, answered: root.torUseAnswered, chosen: root.torUseInfo.torUseChosen })");
    const { note, answered, chosen } = JSON.parse(s);
    if (note || !answered || chosen !== true) throw new Error(s);
  }, { timeout: 30000, interval: 500, description: "Node's first Save to be taken" });
});

test("backend module: loaded as a core module, restricted to the app", async () => {
  const log = sessionLog();
  const restricted = log.indexOf(`Restricted ${BACKEND} to ${APP}`);
  const loaded = log.indexOf(`Module loaded: ${BACKEND}`);
  if (restricted < 0) throw new Error("no restriction line in the session log");
  if (loaded < 0) throw new Error("no load line for the backend in the session log");
  if (restricted > loaded) throw new Error("the backend was loaded before its restriction");
});

test("backend module: no ui-host deprecation for the app", async () => {
  const hit = sessionLog().split("\n").find((l) => l.includes("DEPRECATED") && l.includes(APP));
  if (hit) throw new Error(`deprecation logged: ${hit}`);
});

test("backend module: no stopped panel", async (app) => {
  const res = await app.findByProperty("objectName", "appStopped.root");
  const shown = (res.matches ?? []).filter((m) => m.visible !== false);
  if (shown.length) throw new Error("the app's stopped panel is shown");
});

run();
