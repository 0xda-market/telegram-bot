import assert from "node:assert/strict";
import test from "node:test";
import { mountQuantBoard } from "../webapp/adapter/quant-board.js";
import { quantCopy, reasonKey } from "../webapp/adapter/quant-board-copy.js";
import { createTelegramHost } from "../webapp/adapter/telegram-host.js";

process.env.TZ = "UTC";

class Element {
  constructor(tag) { this.tag = tag; this.children = []; this.events = {}; this.attributes = {}; this.style = {}; this.value = ""; }
  set textContent(value) { this.children = [value]; }
  append(...children) { this.children.push(...children); }
  replaceChildren(...children) { this.children = children; }
  setAttribute(name, value) { this.attributes[name] = value; }
  addEventListener(name, callback) { this.events[name] = callback; }
  showModal() { this.open = true; }
  focus() { this.focused = true; }
  close() { this.open = false; this.events.close?.(); }
  getBoundingClientRect() { return { left: 0, width: 334 }; }
  all() { return [this, ...this.children.flatMap((child) => child.all?.() || [])]; }
  named(className) { return this.all().filter((element) => (element.className ?? element.attributes.class)?.split(" ").includes(className)); }
  find(className) { return this.named(className)[0]; }
  text() { return this.children.map((child) => child.text?.() ?? child).join(" ").replace(/\s+/g, " "); }
}
const widths = (bar) => bar.children.map((part) => part.children[0].style.width);
const settle = () => new Promise((resolve) => setImmediate(resolve));
const summary = { trades: 40, wins: 30, break_even_wins: 29, net_pnl: "4.85", luck: 21.5 };
function board(changes = {}) {
  return {
    complete: true, main: "kalman_twap", start_balance: "100.0", shares: 5, min_edge: "0.02", min_trades: 30,
    windows: { first: "2026-12-28T14:25:00Z", last: "2026-12-31T14:20:00Z", due: 864, recorded: 860, lost_in_a_row: 0, mismatches: 4 },
    week: { number: 1, ends_at: "2027-01-04T14:25:00Z" }, weeks: [], gaps: [{ from: "2026-12-29T04:50:00Z", windows: 4, reason: "relay disconnected" }],
    models: { raw: { ...summary, net_pnl: "-3.5" }, kalman_twap: summary },
    curve: [["2026-12-28T15:00:00Z", "-4.8", 2.4, 1], ["2026-12-31T14:00:00Z", "4.85", 21.5, 40]],
    trades: [{ start: "2026-12-31T14:00:00Z", side: "down", price: "0.85", fee: "0.03", pnl: "0.72", p_up: 0.03, outcome: "down" }],
    ...changes
  };
}
const main = (changes) => ({ models: { kalman_twap: { ...summary, ...changes } } });
const nextWeek = { windows: { ...board().windows, last: "2027-01-04T16:20:00Z", due: 2040 }, week: { number: 2, ends_at: "2027-01-11T14:25:00Z" } };
async function mount(answers, { setQuantAlerts, ...options } = {}) {
  const events = {};
  const document = { visibilityState: "visible", createElement: (tag) => new Element(tag), createElementNS: (_, tag) => new Element(tag),
    addEventListener: (name, callback) => { events[name] = callback; } };
  const transport = { setQuantAlerts, async quantBoard() { const next = await (answers.length > 1 ? answers.shift() : answers[0]); if (next instanceof Error) throw next; return next; } };
  const app = mountQuantBoard({ document, transport, locale: "en", now: () => Date.parse("2026-12-31T14:30:00Z"), ...options });
  await settle();
  return { ...app, document, again: async () => { events.visibilitychange(); await settle(); } };
}

test("the card puts the result next to the reach of luck and gives no verdict inside a week", async () => {
  const { root } = await mount([board()]);
  assert.match(root.text(), /Recording \+4\.85 USDT on 100 USDT in 3 days, 40 trades.*Within luck.*−22 to \+22.*No verdict yet.*Day 3 of 7 the week ends on Mon 4 Jan/);
  assert.deepEqual(widths(root.find("is-days")), ["100%", "100%", "100%", "0%", "0%", "0%", "0%"]);

  const above = await mount([board(main({ net_pnl: "30" }))]);
  assert.match(above.root.text(), /Above the zone for now We judge on Monday\. In mid-week the line leaves the zone upwards even without any edge, about one time in 13\./);
  assert.doesNotMatch(above.root.text(), /Beyond luck/);
  assert.match((await mount([board(main({ net_pnl: "-30" }))])).root.text(), /Below the zone for now.*downwards even in pure guessing, about one time in 6\./);
  // The odds are known for the first week only.
  const later = { ...nextWeek, windows: { ...nextWeek.windows, due: 2700 } };
  assert.match((await mount([board({ ...later, ...main({ net_pnl: "30" }) })])).root.text(), /upwards even without any edge\. Day 3 of 7 week 2 ends on Mon 11 Jan/);
});

test("few trades, silence, no record and an empty balance are named", async () => {
  const early = await mount([board(main({ trades: 11 }))]);
  assert.match(early.root.text(), /11 of 30 trades until the first verdict Too early to judge.*it is noise/);
  assert.deepEqual(widths(early.root.find("is-trades")).map((width) => width === "100%"), Array.from({ length: 30 }, (_, index) => index < 11));

  const gaps = [{ from: "2026-12-31T14:25:00Z", windows: 3, reason: "incomplete spot series" }];
  const windows = { ...board().windows, lost_in_a_row: 3 };
  assert.match((await mount([board({ windows, gaps })])).root.text(), /Silent since 14:25.*3 windows missed in a row: too few fresh BTC prices from OKX\. The recorder tries again/);
  assert.match((await mount([board({ windows, gaps: [{ ...gaps[0], reason: null }] })])).root.text(), /the recorder left no trace of them\. It seems to have stopped/);
  const scoring = await mount([board({ windows, gaps, complete: false })]);
  assert.match(scoring.root.text(), /Still scoring.*The numbers will still grow/);
  assert.doesNotMatch(scoring.root.text(), /Silent|missed/);

  const low = await mount([board(main({ net_pnl: "-98", trades: 100, wins: 40 })),
    board(main({ net_pnl: "-94", trades: 101, wins: 41 }))]);
  assert.match(low.root.text(), /Low balance.*Below the zone for now.*Cheaper trades/);
  assert.doesNotMatch(low.dialog.text(), /Worse than luck|result is clear/);
  // A winning five-share fill costing 1 USDT fits the remaining 2 and returns 5.
  await low.again();
  assert.match(low.root.text(), /−94.00.*101 trades/);
  assert.doesNotMatch(low.root.text(), /Low balance/);
});

test("without a recorded window the card and its screen give the reasons", async () => {
  const empty = (reasons) => ({ ...board(), models: {}, windows: { recorded: 0, rejected: Object.values(reasons).reduce((sum, count) => sum + count, 0) }, rejected_reasons: reasons });
  const { root, dialog } = await mount([empty({ 'unexpected frame "N"': 33 })]);
  assert.match(root.text(), /No records 0 windows recorded 33 windows rejected since the start The reason is the same for all: OKX answers in a way the recorder does not expect\. This will not pass by itself.*Week not started/);
  root.find("quant-open").events.click();
  assert.match(dialog.text(), /33 windows rejected since the start\. The reason is the same.*How it works/);

  const mixed = await mount([empty({ "late book": 3, "relay disconnected": 20, "connection refused": 9, "stale book": 1 })]);
  assert.match(mixed.root.text(), /Most common reason: no connection to the OKX exchange/);
  assert.match(mixed.dialog.text(), /There was no connection to the OKX exchange 29 windows Market prices arrived too late 4 windows/);
  assert.match((await mount([empty({})])).root.text(), /No records 0 windows recorded waiting for the first one Week not started/);
});

test("the verdict of a finished week stays until the next trade, on both screens", async () => {
  const weeks = [{ ...summary, number: 1, trades: 90, net_pnl: "40", luck: 30, verdict: "above zero" }];
  const { root, dialog } = await mount([board({ ...nextWeek, weeks, ...main({ trades: 90, net_pnl: "40", luck: 30 }) })]);
  assert.match(root.text(), /Week 1 recorded \+40\.00 USDT on 100 USDT in 1 week, 90 trades.*Beyond luck.*Now week 2 has to repeat it.*7 of 7 week 2 is next/);
  assert.match(dialog.text(), /What you would have earned Beyond luck \+40\.00.*Week 1: beyond luck.*Weekly verdicts Week 1 · \+40\.00 Beyond luck/);

  // The first trade of the new week makes the state now an ordinary mid-week state again.
  const further = await mount([board({ ...nextWeek, weeks, ...main({ trades: 91, net_pnl: "41", luck: 30 }) })]);
  assert.match(further.root.text(), /\+41\.00.*91 trades.*Above the zone for now/);
  assert.match(further.dialog.text(), /What you would have earned Above the zone for now \+41\.00/);
});

test("the detail screen opens with Telegram's back control and explains a trade", async () => {
  let back = null;
  const { root, dialog } = await mount([board()], { host: { showBack(callback) { back = callback; return () => { back = null; }; } } });
  root.find("quant-open").events.click();
  assert.equal(dialog.open, true);
  assert.match(dialog.text(), /Down at 85 ¢ 14:00–14:05 \+0\.72.*gave “down” 97%.*asked 85 ¢.*5 shares for 4\.25.*BTC closed lower: 5\.00 came back, \+0\.72 USDT/);
  assert.match(dialog.text(), /Minute average · main \+4\.85.*Last price −3\.50.*860 windows of 864 recorded\..*Tue, 04:50–05:10 there was no connection to the OKX exchange 4 windows.*disagreed in 4 windows of 860/);

  back();
  assert.equal(dialog.open, false);
  assert.equal(back, null);
});

test("a button in the chat opens the screen before the figures are there", async (context) => {
  context.mock.method(console, "error", () => {});
  let answer;
  const { root, dialog, open } = await mount([new Promise((resolve) => { answer = resolve; }), new Error("down"), board()]);
  open();
  const screen = dialog.find("quant-screen");
  assert.equal(dialog.open, true);
  assert.equal(dialog.focused, true);
  assert.equal(screen.attributes["aria-busy"], "true");
  assert.match(screen.text(), /What you would have earned/);
  assert.equal(screen.find("quant-bone").attributes["aria-label"], "Loading");

  answer(new Error("down"));
  await settle();
  assert.equal(screen.attributes["aria-busy"], "false");
  assert.match(dialog.text(), /temporarily unavailable\. Try again/);
  assert.equal(screen.children.length, 0);
  await dialog.find("quant-refresh").find("trading-copy-action").events.click();
  await dialog.find("quant-refresh").find("trading-copy-action").events.click();
  assert.match(screen.text(), /What you would have earned Within luck \+4\.85/);
  assert.equal(dialog.find("quant-refresh").children.length, 0);
  assert.match(root.text(), /\+4\.85/);
});

test("the switch asks the bot to write, and an older answer does not turn it back", async () => {
  const saves = [];
  const setQuantAlerts = (enabled) => new Promise((resolve) => { saves.push([enabled, async () => { resolve({ enabled }); await settle(); }]); });
  const [older, slow] = [Promise.withResolvers(), Promise.withResolvers()];
  const { dialog, again } = await mount([board({ alerts: false }), older.promise, board({ alerts: true }), slow.promise, board({ alerts: false })], { setQuantAlerts });
  const toggle = dialog.find("quant-switch");
  const isOn = () => toggle.attributes["aria-checked"] === "true";
  assert.match(dialog.text(), /Message me in the chat When the recording stops or comes back and when a week ends\. Nothing else\. How it works/);
  assert.deepEqual([toggle.attributes.role, toggle.attributes["aria-label"], isOn()], ["switch", "Message me in the chat", false]);

  // The document was asked for before the press and answers after the choice is saved.
  await again();
  toggle.events.click();
  toggle.events.click();
  assert.equal(isOn(), true);
  await saves[0][1]();
  older.resolve(board({ alerts: false }));
  await settle();
  assert.equal(isOn(), true);

  // Both are asked for while the choice is being saved, and the second one answers after that.
  toggle.events.click();
  await again();
  assert.equal(isOn(), false);
  await again();
  await saves[1][1]();
  slow.resolve(board({ alerts: true }));
  await settle();
  assert.equal(isOn(), false);
  assert.deepEqual(saves.map(([enabled]) => enabled), [true, false]);

  // The next document says the same, so it does not rebuild the screen.
  const section = dialog.find("quant-screen").children[0];
  await again();
  assert.equal(dialog.find("quant-screen").children[0], section);
});

test("a choice that was not saved goes back and says so", async (context) => {
  context.mock.method(console, "error", () => {});
  const answers = [new Error("down"), { enabled: false }];
  const { dialog } = await mount([board({ alerts: true })], { setQuantAlerts: async () => { const next = answers.shift(); if (next instanceof Error) throw next; return next; } });
  const toggle = dialog.find("quant-switch");
  toggle.events.click();
  await settle();
  assert.equal(toggle.attributes["aria-checked"], "true");
  assert.match(dialog.find("is-chat").text(), /Could not save it\. Try again\./);
  toggle.events.click();
  await settle();
  assert.equal(toggle.attributes["aria-checked"], "false");
  assert.doesNotMatch(dialog.text(), /Could not save/);
});

test("a refusal while the choice is on its way clears the screen", async (context) => {
  context.mock.method(console, "error", () => {});
  const denied = () => Object.assign(new Error("denied"), { httpStatus: 403 });
  let fail;
  const { dialog, again } = await mount([board({ alerts: false }), denied(), denied()], { setQuantAlerts: () => new Promise((_, reject) => { fail = reject; }) });
  dialog.find("quant-switch").events.click();
  await again();
  fail(denied());
  await settle();
  assert.equal(dialog.find("quant-screen").children.length, 0);
});

test("a denied switch clears the screen even during a pending refresh", async () => {
  for (const httpStatus of [401, 403]) {
    for (const response of [board(), new Error("offline")]) {
      const older = Promise.withResolvers();
      const app = await mount([board({ alerts: false }), older.promise], {
        setQuantAlerts: async () => { throw Object.assign(new Error("denied"), { httpStatus }); }
      });
      app.root.find("quant-open").events.click();
      app.dialog.find("quant-switch").events.click();
      await settle();
      const cleared = () => {
        assert.equal(app.dialog.open, false);
        assert.equal(app.dialog.find("quant-screen").text(), "");
        assert.doesNotMatch(app.root.text(), /4.85/);
      };
      cleared();
      older.resolve(response);
      await settle();
      cleared();
    }
  }
});

test("without alerts on the server or a recorded window there is no switch", async () => {
  assert.equal((await mount([board()])).dialog.find("quant-switch"), undefined);
  const empty = { ...board({ alerts: false }), models: {}, windows: { recorded: 0, rejected: 0 }, rejected_reasons: {} };
  assert.equal((await mount([empty])).dialog.find("quant-switch"), undefined);
});

test("the slider and a pointer read the line hour by hour and let go of it", async () => {
  const { dialog } = await mount([board()]);
  const reading = () => dialog.find("is-result").children[0].text();
  const now = reading();
  assert.match(now, /What you would have earned Within luck \+4\.85 USDT on 100 USDT · 40 trades · luck ±22/);

  // The trade of the window that opens at 15:00 belongs to the next hour.
  const range = dialog.find("quant-scrub");
  range.value = "1";
  range.events.input();
  assert.match(reading(), /Mon 28 Dec, 15:00 Too early to judge 0\.00 USDT on 100 USDT · 0 trades/);
  range.value = "2";
  range.events.input();
  assert.match(reading(), /Mon 28 Dec, 16:00 Too early to judge −4\.80 USDT on 100 USDT · 1 trade · luck ±2/);
  assert.equal(range.attributes["aria-valuetext"], "Mon 28 Dec, 16:00: −4.80 USDT, 1 trade");
  range.events.blur();
  assert.equal(reading(), now);

  const plot = dialog.find("quant-plot");
  plot.events.pointermove({ clientX: 32.5 });
  assert.match(reading(), /Mon 28 Dec, 16:00 .*−4\.80/);
  plot.events.pointermove({ clientX: 300 });
  assert.equal(reading(), now);
  plot.events.pointerdown({ clientX: 32.5 });
  plot.events.pointerleave();
  assert.equal(reading(), now);
});

test("older trades unfold ten at a time and the newest one is open", async () => {
  const { dialog } = await mount([board({ trades: Array.from({ length: 27 }, () => board().trades[0]) })]);
  const trades = dialog.find("is-trades");
  assert.deepEqual(trades.named("quant-trade").map((row) => row.open === true), Array.from({ length: 27 }, (_, index) => index === 0));
  assert.deepEqual(trades.text().match(/Show \d+ more/g), ["Show 10 more", "Show 10 more", "Show 2 more"]);
});

test("a failed refresh keeps the last state and says so; a first failure offers a retry", async (context) => {
  const report = context.mock.method(console, "error", () => {});
  const stale = await mount([board(), new Error("down"), board()]);
  await stale.again();
  assert.match(stale.root.text(), /Data as of 14:30 \+4\.85.*Could not refresh.*Try again/);
  assert.equal(stale.root.find("quant-open"), undefined);
  await stale.again();
  assert.doesNotMatch(stale.root.text(), /Could not refresh/);

  const failed = await mount([new Error("down"), board()]);
  assert.match(failed.root.text(), /temporarily unavailable.*Try again/);
  await failed.root.find("trading-copy-action").events.click();
  assert.match(failed.root.text(), /\+4\.85/);

  // A document this version cannot draw is no lost connection, so the console has the cause.
  const odd = await mount([board(), { ...board(), curve: null }]);
  await odd.again();
  assert.match(odd.root.text(), /Data as of 14:30 \+4\.85/);
  assert.ok(report.mock.calls.at(-1).arguments[1] instanceof TypeError);
});

test("a request lost on the way is asked again before the card gives up, and then says why", async (context) => {
  context.mock.method(console, "error", () => {});
  context.mock.timers.enable({ apis: ["setTimeout"] });
  const wait = async (milliseconds) => { context.mock.timers.tick(milliseconds); await settle(); };
  const timeout = () => Object.assign(new Error("slow"), { code: "request_timeout" });
  const gateway = () => Object.assign(new Error("bad gateway"), { httpStatus: 502 });

  const woken = await mount([new TypeError("Load failed"), gateway(), board()]);
  assert.equal(woken.root.attributes["aria-busy"], "true");
  assert.doesNotMatch(woken.root.text(), /unavailable/);
  await wait(2_000);
  assert.doesNotMatch(woken.root.text(), /unavailable|4\.85/);
  await wait(5_000);
  assert.match(woken.root.text(), /\+4\.85/);

  const down = await mount([gateway(), gateway(), gateway(), board()]);
  await wait(2_000);
  await wait(5_000);
  assert.match(down.root.text(), /temporarily unavailable\. HTTP 502 Try again/);
  await down.root.find("trading-copy-action").events.click();
  assert.match(down.root.text(), /\+4\.85/);

  // Two slow answers are enough: the reader is not kept waiting for a third.
  let time = Date.parse("2026-12-31T14:30:00Z");
  const slow = await mount([timeout(), timeout(), board()], { now: () => (time += 11_000) });
  await wait(2_000);
  assert.match(slow.root.text(), /temporarily unavailable\. timeout Try again/);

  // An answer that is not lost, such as a refusal of this request, is not repeated.
  const refused = await mount([Object.assign(new Error("invalid"), { httpStatus: 422 }), board()]);
  assert.match(refused.root.text(), /temporarily unavailable\. Try again/);
});

test("no retry starts at the deadline or after a suspended timer resumes", async (context) => {
  context.mock.method(console, "error", () => {});
  context.mock.timers.enable({ apis: ["setTimeout"] });
  for (const [elapsed, resumed] of [[19_000, 21_000], [0, 20_000], [0, 60_000]]) {
    let time = 0;
    let calls = 0;
    const transport = { async quantBoard() { calls++; time = elapsed; throw new TypeError("offline"); } };
    const app = await mount([], { now: () => time, transport });
    if (elapsed === 19_000) assert.match(app.root.text(), /network/);
    time = resumed;
    context.mock.timers.tick(2_000);
    await settle();
    assert.equal(calls, 1);
    assert.match(app.root.text(), /network/);
  }
});

test("denial during backoff cancels the retry and releases the manual button", async (context) => {
  context.mock.method(console, "error", () => {});
  context.mock.timers.enable({ apis: ["setTimeout"] });
  for (const httpStatus of [401, 403]) {
    let calls = 0;
    const transport = {
      async quantBoard() {
        if (++calls === 1) return board({ alerts: false });
        throw calls === 2 ? new TypeError("offline") : Object.assign(new Error("denied"), { httpStatus });
      },
      async setQuantAlerts() { throw Object.assign(new Error("denied"), { httpStatus }); }
    };
    const app = await mount([], { transport });
    app.root.find("quant-open").events.click();
    await settle();
    await app.dialog.find("quant-switch").events.click();
    await settle();
    assert.equal(app.dialog.open, false);
    assert.doesNotMatch(app.root.text(), /4\.85/);
    await app.root.find("trading-copy-action").events.click();
    assert.equal(calls, 3);
    context.mock.timers.tick(2_000);
    await settle();
    assert.equal(calls, 3);
  }
});

test("a stale card and dialog show the last failure until recovery", async (context) => {
  context.mock.method(console, "error", () => {});
  context.mock.timers.enable({ apis: ["setTimeout"] });
  const bad = Object.assign(new Error("gateway"), { httpStatus: 502 });
  const app = await mount([board(), bad, bad, bad, board()]);
  app.root.find("quant-open").events.click();
  await settle();
  for (const delay of [2_000, 5_000]) {
    context.mock.timers.tick(delay);
    await settle();
  }
  for (const place of [app.root, app.dialog]) assert.match(place.text(), /HTTP 502/);
  await app.again();
  for (const place of [app.root, app.dialog]) assert.doesNotMatch(place.text(), /HTTP 502/);
});

test("denial clears admin data and no new mount restores a shared snapshot", async (context) => {
  context.mock.method(console, "error", () => {});
  const key = "0xda-market:quant";
  const saved = new Map();
  Object.defineProperty(globalThis, "localStorage", { configurable: true, value: {
    removeItem: (name) => saved.delete(name), getItem: (name) => saved.get(name), setItem: (name, value) => saved.set(name, value)
  } });
  context.after(() => delete globalThis.localStorage);
  for (const httpStatus of [401, 403]) {
    const denied = Object.assign(new Error("denied"), { httpStatus });
    saved.set(key, JSON.stringify({ at: 1, data: board() }));
    const first = await mount([denied]);
    assert.equal(saved.size, 0);
    assert.doesNotMatch(first.root.text(), /4.85/);
    const app = await mount([board(), board(), denied, new Error("offline")]);
    app.root.find("quant-open").events.click();
    await settle();
    assert.match(app.dialog.text(), /4.85/);
    await app.again();
    assert.equal(app.dialog.open, false);
    assert.equal(app.dialog.find("quant-screen").text(), "");
    await app.again();
    assert.doesNotMatch(app.root.text(), /4.85/);
    assert.equal(saved.size, 0);
  }
});

test("partial and offline week summaries cannot present verdicts", async (context) => {
  context.mock.method(console, "error", () => {});
  const weeks = [{ ...summary, number: 1, verdict: "above zero" }];
  const data = board({ ...nextWeek, weeks });
  const app = await mount([{ ...data, complete: false }, data, new Error("offline")]);
  function pending() {
    for (const node of [app.root, app.dialog]) {
      assert.doesNotMatch(node.text(), /beyond luck|weekly verdicts|week 1 recorded/i);
      assert.equal(node.named("quant-chip").length, 0);
    }
  }
  pending();
  await app.again();
  assert.match(app.root.text(), /Beyond luck/);
  await app.again();
  pending();
});

test("a card out of sight asks for nothing and catches up when it is back", async (context) => {
  context.mock.timers.enable({ apis: ["setTimeout"] });
  let report;
  globalThis.IntersectionObserver = class { constructor(callback) { report = callback; } observe() {} unobserve() {} };
  context.after(() => delete globalThis.IntersectionObserver);
  let time = Date.parse("2026-12-31T14:30:00Z");
  let calls = 0;
  const app = await mount([], { now: () => time, transport: { async quantBoard() { calls++; return board(); } } });
  app.root.isConnected = true;
  const look = async (isIntersecting) => { report([{ target: app.root, isIntersecting, boundingClientRect: { top: 0 } }]); await settle(); };
  const pass = async (milliseconds) => { time += milliseconds; context.mock.timers.tick(milliseconds); await settle(); };
  await app.again();
  assert.equal(calls, 0);
  app.document.visibilityState = "hidden";
  await look(true);
  assert.equal(calls, 0);
  app.document.visibilityState = "visible";
  await app.again();
  assert.equal(calls, 1);
  await look(false);
  await pass(60_000);
  await look(true);
  assert.equal(calls, 1);
  await look(false);
  await pass(300_000);
  await app.again();
  assert.equal(calls, 1);
  await look(true);
  assert.equal(calls, 2);
  await pass(300_000);
  assert.equal(calls, 3);
});

test("refresh every five minutes only while visible", async (context) => {
  context.mock.timers.enable({ apis: ["setTimeout"] });
  let calls = 0;
  const app = await mount([], { transport: { quantBoard: async () => { calls++; return board(); } } });
  app.root.isConnected = true;
  context.mock.timers.tick(299_999);
  assert.equal(calls, 1);
  context.mock.timers.tick(1);
  await settle();
  assert.equal(calls, 2);
  app.document.visibilityState = "hidden";
  await app.again();
  context.mock.timers.tick(600_000);
  assert.equal(calls, 2);
  app.document.visibilityState = "visible";
  await app.again();
  assert.equal(calls, 3);
});

test("an unchanged document does not rebuild the screen under the reader", async () => {
  const { dialog, again } = await mount([board()]);
  const before = dialog.find("quant-screen").children[0];
  await again();
  assert.equal(dialog.find("quant-screen").children[0], before);
});

test("reasons of the recorder map to plain words", () => {
  const known = { link: "relay disconnected", feed: "no index price for second N", format: 'unexpected frame "N"', late: "stale book", market: "HTTP N", other: "flat minute", absent: null };
  for (const [key, reason] of Object.entries(known)) assert.equal(reasonKey(reason), key);
  for (const locale of ["uk", "en"]) for (const key of Object.keys(known)) assert.equal(quantCopy(locale).reasons[key].length, 2);
});

test("Ukrainian numbers take the preposition and the form that sound right", () => {
  const t = quantCopy("uk-UA");
  assert.deepEqual([[76, 101], [9, 12], [264, 346], [1682, 2214]].map(([wins, all]) => t.wonOf(wins, all).replace(/\s/g, " ")), ["76 зі 101", "9 із 12", "264 із 346", "1 682 із 2 214"]);
  assert.match(t.recorded(841, 865), /^Записано 841 вікно з 865\./);
  assert.match(t.recorded(716, 747), /^Записано 716 вікон із 747\./);
  assert.match(t.limits(1, 841, "5")[1][1], /розійшлися в 1 вікні із 841/);
  assert.match(t.outside("вівторок", true, true), /^Судимо у вівторок.* із зони вгору .* з 13\.$/);
  assert.match(t.outside("понеділок", false, true), /^Судимо в понеділок.* із зони вниз .* з 6\.$/);
});

test("the host shows and removes Telegram's back control, and works without it", () => {
  const calls = [];
  const BackButton = Object.fromEntries(["onClick", "offClick", "show", "hide"].map((name) => [name, () => calls.push(name)]));
  createTelegramHost({ BackButton }).showBack(() => {})();
  assert.deepEqual(calls, ["onClick", "show", "offClick", "hide"]);
  createTelegramHost({}).showBack(() => {})();
});

test("a queued retry checks its deadline when the preceding read finishes", async (context) => {
  context.mock.method(console, "error", () => {});
  context.mock.timers.enable({ apis: ["setTimeout"] });
  const { createTelegramTransport } = await import("../webapp/adapter/telegram-transport.js");
  let time = 0;
  let calls = 0;
  const gate = Promise.withResolvers();
  const transport = createTelegramTransport({
    telegram: { initData: "signed" },
    fetchImpl: async (url) => {
      if (url.endsWith("/paper-bank")) return gate.promise;
      calls++;
      throw new TypeError("offline");
    }
  });
  const app = await mount([], { now: () => time, transport });
  const bank = transport.paperBank();
  await settle();
  time = 2_000;
  context.mock.timers.tick(2_000);
  await settle();
  time = 21_000;
  gate.resolve({ ok: true, status: 200, json: async () => ({ status: "ok", data: {} }) });
  await bank;
  await settle();
  assert.equal(calls, 1);
  assert.match(app.root.text(), /network/);
});

test("a queued board refresh does not fetch after the alert switch denies access", async (context) => {
  context.mock.method(console, "error", () => {});
  const { createTelegramTransport } = await import("../webapp/adapter/telegram-transport.js");
  const gate = Promise.withResolvers();
  const answer = (data) => ({ ok: true, status: 200, json: async () => ({ status: "ok", data }) });
  let calls = 0;
  const transport = createTelegramTransport({
    telegram: { initData: "signed" },
    fetchImpl: async (url) => {
      if (url.endsWith("/paper-bank")) return gate.promise;
      calls++;
      return answer(board({ alerts: false }));
    }
  });
  const app = await mount([], { transport: { ...transport, async setQuantAlerts() {
    throw Object.assign(new Error("denied"), { httpStatus: 403 });
  } } });
  const bank = transport.paperBank();
  app.root.find("quant-open").events.click();
  await settle();
  await app.dialog.find("quant-switch").events.click();
  await settle();
  gate.resolve(answer({}));
  await bank;
  await settle();
  assert.equal(calls, 1);
  assert.doesNotMatch(app.root.text(), /4\.85/);
});
