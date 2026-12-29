// intents_module delivers this app's seven intents to its backend, monero_wallet_ui_backend. The
// fixture app monero_intent_probe (tests/fixtures/intent-probe) asks for each from its own
// backend; the chooser offers the Monero wallet, it is picked, and the probe reads the answer.
// The other way round, the backend asks for the two intents the app uses, and the fixture app
// monero_intent_provider (tests/fixtures/intent-provider) answers them from deliver() as set
// here. ui-tests open both beside this app (see flake.nix). Basecamp opens a request only just
// after a click in the asking app's screen, so each ask here follows a real click there: the
// probe's Ask, or the wallet's title. Nothing here needs a wallet or a node. Run with
// `nix run .#ui-tests`.
import { readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

const APP = "monero_wallet_ui";
const PAY_TO = "5" + "A".repeat(94);

function sessionLog() {
  const logs = join(process.env.BASECAMP_TEST_USER_DIR, "logs");
  const file = readdirSync(logs).filter((f) => /^basecamp_.*\.log$/.test(f)).sort().pop();
  if (!file) throw new Error(`no session log in ${logs}`);
  return readFileSync(join(logs, file), "utf8");
}

// Evaluated in the context of the object, so the ids of its file resolve.
async function evalOn(app, objectName, expression) {
  const match = ((await app.findByProperty("objectName", objectName)).matches ?? [])[0];
  if (!match) throw new Error(`no ${objectName}`);
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}
const probe = (app, expression) => evalOn(app, "probe.root", expression);
const wallet = (app, expression) => evalOn(app, "moneroWalletRoot", expression);
const provider = (app, expression) => evalOn(app, "provider.root", expression);
const PROVIDER = "monero_intent_provider";
const PROBE = "monero_intent_probe";

// A person's click: real input on the object, which Basecamp sees in the screen it falls in.
async function press(app, objectName) {
  const m = ((await app.findByProperty("objectName", objectName)).matches ?? []).find((x) => x.visible !== false);
  if (!m) throw new Error(`no visible ${objectName}`);
  await app.inspector.send("click", { objectId: m.id });
}
// An app in front, as a hand-off raises its provider; Basecamp's sidebar lives in its own engine.
// A launcher click can go unheard while Basecamp raises another app: click again until it's in front.
async function showApp(app, name) {
  await app.waitFor(async () => {
    if (await evalOn(app, `sidebar.app.${name}`, "backend.currentVisibleApp") === name) return;
    await press(app, `sidebar.app.${name}`);
    await new Promise((r) => setTimeout(r, 750));
    if (await evalOn(app, `sidebar.app.${name}`, "backend.currentVisibleApp") !== name) throw new Error("not in front");
  }, { timeout: 15000, interval: 250, description: `${name} in front` });
}
// The wallet asks straight from a click in its screen: its title, which does nothing itself.
async function askFromClick(app, expression) {
  await showApp(app, APP);
  await press(app, "walletTitle");
  await wallet(app, expression);
}

// The probe asks, from a click on its Ask; the chooser offers the Monero wallet, and it is picked.
async function ask(app, intent, params) {
  await showApp(app, PROBE);
  await probe(app, `intent = ${JSON.stringify(intent)}; paramsJson = ${JSON.stringify(JSON.stringify(params))}`);
  await press(app, "probe.ask");
  // From the chooser's Open button: an item inside its file, where the file's ids resolve.
  await app.waitFor(async () => {
    const shown = await evalOn(app, "intentChooserConfirm",
      `JSON.stringify({ visible: root.visible, intent: d.intentName, offered: d.providers.map(function (p) { return p.moduleName }) })`);
    const s = JSON.parse(shown);
    if (!s.visible || s.intent !== intent || !s.offered.includes(APP))
      throw new Error(`${shown}; the probe: ${await probe(app, "backend.outcome")}`);
  }, { timeout: 20000, interval: 250, description: `the chooser for ${intent} offering the Monero wallet` });
  await evalOn(app, "intentChooserConfirm", `d.answer("${APP}")`);
}

// The probe's answer, once it has one.
async function answer(app, intent) {
  let outcome = "";
  await app.waitFor(async () => {
    outcome = await probe(app, "backend.outcome");
    if (outcome === "asking" || outcome === "waiting") throw new Error(outcome);
  }, { timeout: 20000, interval: 250, description: `the answer to ${intent}` });
  return outcome;
}

test("intents: the wallet and the probe are up", async (app) => {
  await app.waitFor(async () => {
    if (await wallet(app, "root.ready") !== true) throw new Error("the wallet");
    if (await probe(app, "ready") !== true) throw new Error("the probe");
  }, { timeout: 60000, interval: 500, description: "both views and their backends" });
});

test("intents: monero.accounts.manage is answered by the wallet's backend", async (app) => {
  await ask(app, "monero.accounts.manage", {});
  const outcome = await answer(app, "monero.accounts.manage");
  if (outcome !== "ok") throw new Error(`the probe got ${outcome}`);
  if (!sessionLog().includes(`${APP}: monero.accounts.manage for`))
    throw new Error("the backend did not say it took monero.accounts.manage");
});

test("intents: monero.wallet.unlock naming no wallet is a bad request", async (app) => {
  await ask(app, "monero.wallet.unlock", { wallet: "" });
  const outcome = await answer(app, "monero.wallet.unlock");
  if (outcome !== "error: bad_request") throw new Error(`the probe got ${outcome}`);
  if (!/monero\.wallet\.unlock for monero_intent_probe\S* names no wallet/.test(sessionLog()))
    throw new Error("the backend did not say why it refused");
  if (await wallet(app, "root.unlockPending") !== false) throw new Error("the view shows an unlock waiting");
});

test("intents: monero.wallet.unlock waits on screen, and closing the sheet answers cancelled", async (app) => {
  await ask(app, "monero.wallet.unlock", { wallet: "asked-for" });
  await app.waitFor(async () => {
    const s = JSON.parse(await wallet(app,
      `JSON.stringify({ backend: root.backend.unlockWallet, pending: root.unlockPending, open: openWalletSheet.opened, name: root.openTarget })`));
    if (s.backend !== "asked-for" || !s.pending || !s.open || s.name !== "asked-for") throw new Error(JSON.stringify(s));
  }, { timeout: 20000, interval: 250, description: "the backend to hold the unlock, and the open sheet to show it" });
  if (await evalOn(app, "unlockAskedLine", "visible") !== true) throw new Error("no line saying another app asked");
  if (await probe(app, "backend.outcome") !== "waiting") throw new Error("answered before the person decided");
  // A close for a request the sheet no longer shows leaves this one waiting.
  await wallet(app, 'root.backend.dismissUnlock("an-earlier-request")');
  await new Promise((r) => setTimeout(r, 1500));
  if (await probe(app, "backend.outcome") !== "waiting") throw new Error("a close for another request answered this one");
  await wallet(app, "openWalletSheet.close()");
  const outcome = await answer(app, "monero.wallet.unlock");
  if (outcome !== "error: cancelled") throw new Error(`the probe got ${outcome}`);
  await app.waitFor(async () => {
    if (await wallet(app, "root.unlockPending") !== false) throw new Error("still pending");
  }, { timeout: 10000, interval: 250, description: "the view to forget the unlock" });
});

// Well typed, so intents_module delivers it: only the backend's own check refuses 13 decimal places.
test("intents: monero.wallet.send with more places than a piconero is refused by the backend", async (app) => {
  await ask(app, "monero.wallet.send", { address: PAY_TO, amount: "0.0000000000001" });
  const outcome = await answer(app, "monero.wallet.send");
  if (outcome !== "error: bad_request") throw new Error(`the probe got ${outcome}`);
  if (!/monero\.wallet\.send for monero_intent_probe\S* is a bad request/.test(sessionLog()))
    throw new Error("the backend did not say it refused the request");
  if (await wallet(app, "root.pendingSend !== null || root.backend.sendFillJson !== ''") !== false)
    throw new Error("the refused request was held for the Send tab");
});

test("intents: monero.wallet.send is held for the Send tab until a wallet opens", async (app) => {
  await ask(app, "monero.wallet.send", { address: PAY_TO, amount: "0.5" });
  const outcome = await answer(app, "monero.wallet.send");
  if (outcome !== "ok") throw new Error(`the probe got ${outcome}`);
  await app.waitFor(async () => {
    const s = JSON.parse(await wallet(app,
      `JSON.stringify({ fill: root.pendingSend, left: root.backend.sendFillJson })`));
    if (!s.fill || s.fill.address !== PAY_TO || s.fill.amount !== "0.5" || !/^monero_intent_probe/.test(s.fill.by) || s.left !== "")
      throw new Error(JSON.stringify(s));
  }, { timeout: 10000, interval: 250, description: "the view to hold the fill, taken off the backend" });
  await wallet(app, "root.pendingSend = null");
});

// intents_module passes cancelled, bad_request and failed on, and nothing else: the backend logs why.
test("intents: monero.wallet.review_send with no wallet open is refused, and the log says why", async (app) => {
  await ask(app, "monero.wallet.review_send", { requestId: "s1" });
  const outcome = await answer(app, "monero.wallet.review_send");
  if (outcome !== "error: failed") throw new Error(`the probe got ${outcome}`);
  if (!sessionLog().includes(`${APP}: answered failed: no wallet open`))
    throw new Error("the backend did not log why it refused");
});

// Well typed, so intents_module delivers it: only the backend's own check refuses a txid that isn't one.
test("intents: monero.wallet.tx_key for a txid that isn't one is refused by the backend", async (app) => {
  await ask(app, "monero.wallet.tx_key", { txid: "not-a-txid" });
  const outcome = await answer(app, "monero.wallet.tx_key");
  if (outcome !== "error: bad_request") throw new Error(`the probe got ${outcome}`);
  if (!/monero\.wallet\.tx_key for monero_intent_probe\S* is a bad request/.test(sessionLog()))
    throw new Error("the backend did not say it refused the request");
  if (await wallet(app, "root.shareRequest") !== "") throw new Error("the refused request waits on screen");
});

// Well typed, so intents_module delivers it: only the backend's own checks refuse these, and a test profile
// has no wallet to ask about, so nothing reaches the person.
test("intents: monero.wallet.automate with a module that isn't a module name, or a wallet that doesn't exist, is a bad request", async (app) => {
  for (const params of [{ wallet: "w", module: "Not A Module", scope: "duties" }, { wallet: "no-such-wallet", module: "zxmr_module", scope: "duties" }]) {
    await ask(app, "monero.wallet.automate", params);
    const outcome = await answer(app, "monero.wallet.automate");
    if (outcome !== "error: bad_request") throw new Error(`the probe got ${outcome} for ${JSON.stringify(params)}`);
    if (await wallet(app, "root.automateAskRequest") !== "") throw new Error("the refused request waits on screen");
  }
  if (!/monero\.wallet\.automate for monero_intent_probe\S* is a bad request/.test(sessionLog()))
    throw new Error("the backend did not say it refused the request");
});

test("intents: monero.addresses.share waits for a wallet, and Decline answers cancelled", async (app) => {
  await ask(app, "monero.addresses.share", { purpose: "Be paid back",
    effect: { schema: "monero.address.v1", chain: "monero:76ee3cc98646292206cd3e86f74d88b4", label: "zXMR redemption 1" } });
  await app.waitFor(async () => {
    const s = JSON.parse(await wallet(app,
      `JSON.stringify({ kind: root.backendShare.kind, label: root.backendShare.label, network: root.backendShare.network })`));
    if (s.kind !== "address" || s.label !== "zXMR redemption 1" || s.network !== "stagenet") throw new Error(JSON.stringify(s));
  }, { timeout: 20000, interval: 250, description: "the backend to hold the request" });
  if (await evalOn(app, "shareWaitsNotice", "visible") !== true) throw new Error("the Wallets screen doesn't say it waits");
  if (await probe(app, "backend.outcome") !== "waiting") throw new Error("answered before the person decided");
  await showApp(app, APP);
  await press(app, "shareWaitsDecline");
  const outcome = await answer(app, "monero.addresses.share");
  if (outcome !== "error: cancelled") throw new Error(`the probe got ${outcome}`);
  if (await wallet(app, "root.shareRequest") !== "") throw new Error("still on screen");
});

// The provider's chooser, picked, for an ask from this app's backend.
async function pickProvider(app, intent) {
  await app.waitFor(async () => {
    const s = JSON.parse(await evalOn(app, "intentChooserConfirm",
      `JSON.stringify({ visible: root.visible, intent: d.intentName, offered: d.providers.map(function (p) { return p.moduleName }) })`));
    if (!s.visible || s.intent !== intent || !s.offered.includes(PROVIDER)) throw new Error(JSON.stringify(s));
  }, { timeout: 20000, interval: 250, description: `the chooser for ${intent} offering the provider` });
  await evalOn(app, "intentChooserConfirm", `d.answer("${PROVIDER}")`);
}
const answerWith = (app, intent, error) =>
  provider(app, `backend.setAnswer(${JSON.stringify(intent)}, ${JSON.stringify(error)})`);
async function deliveredTo(app, intent, count) {
  let d = [];
  await app.waitFor(async () => {
    d = JSON.parse(await provider(app, "backend.deliveredJson")).filter((x) => x.intent === intent);
    if (d.length < count) throw new Error(`${d.length} of ${count}`);
  }, { timeout: 20000, interval: 250, description: `${count} deliveries of ${intent}` });
  const last = d[d.length - 1];
  if (last.requester !== `${APP}_backend`) throw new Error(`${intent} came from ${last.requester}`);
  return last;
}
async function ended(app, prop) {
  let a = {};
  await app.waitFor(async () => {
    a = JSON.parse(await wallet(app, `root.backend.${prop}`));
    if (!a.state || a.state === "asking" || a.state === "waiting") throw new Error(JSON.stringify(a));
  }, { timeout: 20000, interval: 250, description: `${prop} to end` });
  return a;
}
async function expectNote(app, expression, want, what) {
  let got;
  await app.waitFor(async () => {
    got = await wallet(app, expression);
    if (got !== want) throw new Error(JSON.stringify(got));
  }, { timeout: 10000, interval: 250, description: what });
}

test("intents: Open Monero Node asks monero.node.configure for the network shown", async (app) => {
  if (await provider(app, "ready") !== true) throw new Error("the provider is not up");
  const network = await wallet(app, "root.activeNetwork");
  await answerWith(app, "monero.node.configure", "bad_request");
  await askFromClick(app, "root.manageLocalNode()");
  await pickProvider(app, "monero.node.configure");
  const d = await deliveredTo(app, "monero.node.configure", 1);
  if (JSON.stringify(d.params) !== JSON.stringify({ network })) throw new Error(JSON.stringify(d.params));
  await ended(app, "nodeAskJson");
  await expectNote(app, "root.nodeIntentNote", "That request did not go through (bad_request).", "the node note");
  await answerWith(app, "monero.node.configure", "");
  await askFromClick(app, "root.manageLocalNode()");
  await pickProvider(app, "monero.node.configure");
  await deliveredTo(app, "monero.node.configure", 2);
  if ((await ended(app, "nodeAskJson")).state !== "ok") throw new Error("not ok");
  await expectNote(app, "root.nodeIntentNote", "", "no note once it went through");
});

// With no click behind it, Basecamp doesn't open an ask: it waits unseen, and the view says nothing
// went wrong. A click on the button asks again, and that one opens.
test("intents: an ask with no click behind it waits unseen; one from a click opens", async (app) => {
  await answerWith(app, "monero.node.configure", "");
  const before = JSON.parse(await provider(app, "backend.deliveredJson")).length;
  await wallet(app, "root.manageLocalNode()");
  await new Promise((r) => setTimeout(r, 3000));
  const a = JSON.parse(await wallet(app, "root.backend.nodeAskJson"));
  if (a.state !== "waiting") throw new Error(`not waiting: ${JSON.stringify(a)}`);
  if (JSON.parse(await provider(app, "backend.deliveredJson")).length !== before) throw new Error("delivered without a click");
  if (await wallet(app, "root.nodeIntentNote") !== "") throw new Error("a note for an ask still waiting");
  await askFromClick(app, "root.manageLocalNode()");
  await pickProvider(app, "monero.node.configure");
  const b = await ended(app, "nodeAskJson");
  if (b.state !== "ok" || b.n !== a.n + 1) throw new Error(JSON.stringify(b));
});

test("intents: Manage Tor asks tor.manage; a newer ask withdraws the older", async (app) => {
  await answerWith(app, "tor.manage", "hold");
  await askFromClick(app, "root.manageTor()");
  await pickProvider(app, "tor.manage");
  await deliveredTo(app, "tor.manage", 1);
  const first = JSON.parse(await wallet(app, "root.backend.torAskJson"));
  if (first.state !== "waiting") throw new Error(`the first ask: ${JSON.stringify(first)}`);
  await askFromClick(app, "root.manageTor()");
  await pickProvider(app, "tor.manage");
  await deliveredTo(app, "tor.manage", 2);
  await provider(app, `backend.release("tor.manage", "failed")`);
  await app.waitFor(async () => {
    if (!sessionLog().includes(`dropped a response from ${PROVIDER}_backend`)) throw new Error("not dropped");
  }, { timeout: 10000, interval: 250, description: "the older ask's answer dropped" });
  const a = await ended(app, "torAskJson");
  if (a.n !== first.n + 1 || a.state !== "error" || a.error !== "failed") throw new Error(JSON.stringify(a));
  await expectNote(app, "root.torNote", "That request did not go through (failed).", "the Tor note");
  await answerWith(app, "tor.manage", "cancelled");
  await askFromClick(app, "root.manageTor()");
  await pickProvider(app, "tor.manage");
  await deliveredTo(app, "tor.manage", 3);
  if ((await ended(app, "torAskJson")).state !== "cancelled") throw new Error("not cancelled");
  await expectNote(app, "root.torNote", "", "nothing said when the person cancelled");
});

run();
