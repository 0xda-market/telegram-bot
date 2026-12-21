import assert from "node:assert/strict";
import test from "node:test";
import { mountSignals } from "../webapp/adapter/paper-signals.js";

class Element {
  constructor(tag) { this.tag = tag; this.children = []; this.events = {}; this.textContent = ""; }
  append(...children) { this.children.push(...children); }
  replaceChildren(...children) { this.children = children; }
  setAttribute() {}
  addEventListener(name, callback) { this.events[name] = callback; }
  find(tag) { return this.tag === tag ? this : this.children.map((item) => item.find(tag)).find(Boolean); }
  text() { return [this.textContent, ...this.children.map((item) => item.text())].join(" "); }
}
const document = { createElement: (tag) => new Element(tag) };
const settle = () => new Promise((resolve) => setImmediate(resolve));

function byText(el, label) {
  return el.textContent === label ? el : el.children.map(child => byText(child, label)).find(Boolean);
}
const id = "987654321012345678";
const row = { opening_id: id, instrument: "BTC", side: "long", status: "open", unique_code: "abc" };
function fixture(transport) {
  let poll, changes = 0;
  const timers = {
    setInterval(fn, ms) { assert.equal(ms, 15000); poll = fn; return 1; },
    clearInterval() { poll = null; }
  };
  const root = mountSignals({ document, transport, locale: "en", timers, onChange() { changes++; } });
  root.open = true;
  root.events.toggle();
  return { root, changes: () => changes, poll: () => poll };
}
async function expand(root) {
  await settle();
  const card = root.find("div").find("details");
  card.open = true;
  card.events.toggle();
  await settle();
  return card;
}

test("one confirmed action, no blind retry on timeout, server state wins", async () => {
  const writes = [];
  const f = fixture({
    async paperActivity() { return [{ ...row, accepted: writes.length > 0 }]; },
    async paperSignal(key) {
      assert.equal(key, id);
      return { status: "open", open_price: "99", signal: { signal_price: "101" } };
    },
    async changePaperSignal(key, action) { writes.push([key, action]); throw new Error("timeout"); }
  });
  const card = await expand(f.root);
  assert.match(card.text(), /Trader entry: 99.*Signal price: 101/);
  byText(card, "Enter simulation").events.click();
  assert.equal(writes.length, 0);
  const click = byText(card, "Confirm").events.click;
  await Promise.all([click(), click()]);
  await settle();
  assert.deepEqual(writes, [[id, "accept"]]);
  assert.equal(f.changes(), 1);
  assert.equal(f.poll(), null);
  assert.match(f.root.text(), /Action not confirmed.*Plan accepted/);
});

test("accepted plans offer cancellation only and pending closes have no actions", async () => {
  let status = "open";
  const f = fixture({
    async paperActivity() { return [row]; },
    async paperSignal() { return { status, plan: { price: "103", margin: "4", planned_loss: "1" } }; }
  });
  const card = await expand(f.root);
  assert.match(card.text(), /Paper entry: 103.*Cancel plan/);
  assert.equal(byText(card, "Enter simulation"), undefined);
  status = "close_pending";
  f.poll()();
  await settle();
  assert.match(card.text(), /Checking close/);
  assert.equal(byText(card, "Cancel plan"), undefined);
  card.open = false;
  card.events.toggle();
  assert.equal(f.poll(), null);
});

test("only confirmed measured plans report net results, including zero", async () => {
  const closed = { ...row, accepted: true, status: "closed" };
  const f = fixture({ async paperActivity() {
    return [closed, { ...closed, result: { entry: "10", exit: "11", net_usdt: "0", fees: "0.1", slippage: "0.2" } }];
  } });
  await settle();
  assert.match(f.root.text(), /Not measured.*Fees: 0.1.*Slippage: 0.2.*Estimated net: 0 USDT/);
  assert.equal(f.poll(), null);
});
