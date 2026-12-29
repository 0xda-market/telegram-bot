import assert from "node:assert/strict";
import test from "node:test";
import { mountQuantBoard } from "../webapp/adapter/quant-board.js";
import { reasonKey } from "../webapp/adapter/quant-board-copy.js";
import { createTelegramHost } from "../webapp/adapter/telegram-host.js";

class Element {
  constructor(tag) { this.tag = tag; this.children = []; this.events = {}; this.attributes = {}; this.value = ""; }
  set textContent(value) { this.children = [value]; }
  append(...children) { this.children.push(...children); }
  replaceChildren(...children) { this.children = children; }
  setAttribute(name, value) { this.attributes[name] = value; }
  addEventListener(name, callback) { this.events[name] = callback; }
  showModal() { this.open = true; }
  close() { this.open = false; this.events.close?.(); }
  all() { return [this, ...this.children.flatMap((child) => child.all?.() || [])]; }
  find(className) { return this.all().find((element) => element.className?.split(" ").includes(className)); }
  text() { return this.children.map((child) => child.text?.() ?? child).join(" ").replace(/\s+/g, " "); }
}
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
async function mount(answers, options = {}) {
  const events = {};
  const document = { visibilityState: "visible", createElement: (tag) => new Element(tag), createElementNS: (_, tag) => new Element(tag),
    addEventListener: (name, callback) => { events[name] = callback; } };
  const transport = { async quantBoard() { const next = answers.length > 1 ? answers.shift() : answers[0]; if (next instanceof Error) throw next; return next; } };
  const app = mountQuantBoard({ document, transport, locale: "en", ...options });
  await settle();
  return { ...app, again: async () => { events.visibilitychange(); await settle(); } };
}

test("the card puts the result next to the reach of luck and gives no verdict inside a week", async () => {
  const { root } = await mount([board()]);
  assert.match(root.text(), /Recording.*\+4\.85 USDT on 100 USDT in 3 days, 40 trades.*Within luck.*−22 to \+22.*No verdict yet.*Day 3 of 7/);

  const above = await mount([board({ models: { kalman_twap: { ...summary, net_pnl: "30" } } })]);
  assert.match(above.root.text(), /Above the zone for now.*can leave the zone without any edge/);
  assert.doesNotMatch(above.root.text(), /Beyond luck/);
});

test("few trades, silence, no record and an empty balance are named", async () => {
  const early = await mount([board({ models: { kalman_twap: { ...summary, trades: 11 } } })]);
  assert.match(early.root.text(), /11 of 30 trades until the first verdict.*it is noise/);

  const gaps = [{ from: "2026-12-31T14:25:00Z", windows: 3, reason: "incomplete spot series" }];
  const windows = { ...board().windows, lost_in_a_row: 3 };
  assert.match((await mount([board({ windows, gaps })])).root.text(), /Silent since.*Missed in a row: 3 windows\. Reason: too few fresh BTC prices/);
  assert.doesNotMatch((await mount([board({ windows, gaps, complete: false })])).root.text(), /Silent|Missed/);

  const none = await mount([{ complete: true, windows: { recorded: 0, rejected: 33 }, rejected_reasons: { 'unexpected frame "N"': 33 } }]);
  assert.match(none.root.text(), /No records.*Rejected since the start: 33 windows.*unknown format/);
  assert.equal(none.root.find("quant-open"), undefined);

  assert.match((await mount([board({ models: { kalman_twap: { ...summary, net_pnl: "-99.3" } } })])).root.text(), /Out of money.*Almost no paper money/);
});

test("the verdict of a finished week shows on the first day of the next one", async () => {
  const { root } = await mount([board({
    windows: { ...board().windows, last: "2027-01-04T16:20:00Z", due: 2040 }, week: { number: 2, ends_at: "2027-01-11T14:25:00Z" },
    weeks: [{ ...summary, number: 1, trades: 90, net_pnl: "40", luck: 30, verdict: "above zero" }]
  })]);
  assert.match(root.text(), /\+40\.00 USDT on 100 USDT in 1 week, 90 trades.*Beyond luck.*next week has to repeat it.*Week 2, day 1 of 7/);
});

test("the detail screen opens with Telegram's back control and explains a trade", async () => {
  let back = null;
  const { root, dialog } = await mount([board()], { host: { showBack(callback) { back = callback; return () => { back = null; }; } } });
  root.find("quant-open").events.click();
  assert.equal(dialog.open, true);
  assert.match(dialog.text(), /Down at 85 ¢.*gave “down” 97%.*asked 85 ¢.*5 shares for 4\.25.*BTC closed lower: 5\.00 came back, \+0\.72 USDT/);
  assert.match(dialog.text(), /Minute average · main.*Windows recorded: 860 of 864.*too few fresh BTC prices from OKX 4 windows/);

  const range = dialog.find("quant-scrub");
  range.value = "1";
  range.events.input();
  assert.match(dialog.text(), /−4\.80 USDT on 100 USDT · 1 trade · luck ±2/);
  range.events.blur();
  assert.match(dialog.text(), /What you would have earned Within luck \+4\.85/);

  back();
  assert.equal(dialog.open, false);
  assert.equal(back, null);
});

test("a failed refresh keeps the last state and says so; a first failure offers a retry", async () => {
  const stale = await mount([board(), new Error("down"), board()]);
  await stale.again();
  assert.match(stale.root.text(), /Data as of.*\+4\.85.*Could not refresh.*Try again/);
  await stale.again();
  assert.doesNotMatch(stale.root.text(), /Could not refresh/);

  const failed = await mount([new Error("down"), board()]);
  assert.match(failed.root.text(), /temporarily unavailable.*Try again/);
  await failed.root.find("trading-copy-action").events.click();
  assert.match(failed.root.text(), /\+4\.85/);
});

test("an unchanged document does not rebuild the screen under the reader", async () => {
  const { dialog, again } = await mount([board()]);
  const before = dialog.find("quant-screen").children[0];
  await again();
  assert.equal(dialog.find("quant-screen").children[0], before);
});

test("reasons of the recorder map to plain words", () => {
  const known = { feed: "no index price for second N", format: 'unexpected frame "N"', late: "stale book", market: "HTTP N", other: "flat minute" };
  for (const [key, reason] of Object.entries(known)) assert.equal(reasonKey(reason), key);
  assert.equal(reasonKey(null), "unfinished");
});

test("the host shows and removes Telegram's back control, and works without it", () => {
  const calls = [];
  const BackButton = Object.fromEntries(["onClick", "offClick", "show", "hide"].map((name) => [name, () => calls.push(name)]));
  createTelegramHost({ BackButton }).showBack(() => {})();
  assert.deepEqual(calls, ["onClick", "show", "offClick", "hide"]);
  createTelegramHost({}).showBack(() => {})();
});
