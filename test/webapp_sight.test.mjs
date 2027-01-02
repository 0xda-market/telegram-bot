import assert from "node:assert/strict";
import test from "node:test";
import { createTelegramTransport } from "../webapp/adapter/telegram-transport.js";

const settle = () => new Promise((resolve) => setImmediate(resolve));

test("sight calls from the top down, once per entry, and the first-sight form only once", async (context) => {
  let report;
  const observed = new Set();
  globalThis.IntersectionObserver = class {
    constructor(callback) { report = callback; }
    observe(element) { observed.add(element); }
    unobserve(element) { observed.delete(element); }
  };
  context.after(() => delete globalThis.IntersectionObserver);
  const { onSight, onFirstSight } = await import("../webapp/adapter/sight.js");
  const [low, high] = [{}, {}];
  const entry = (target, isIntersecting, top) => ({ target, isIntersecting, boundingClientRect: { top } });
  const calls = [];
  const sight = onSight(low, () => calls.push("low"));
  onFirstSight(high, () => calls.push("high"));
  assert.deepEqual([calls, sight.seen()], [[], false]);

  report([entry(low, true, 500), entry(high, true, 10)]);
  assert.deepEqual(calls, ["high", "low"]);
  assert.equal(observed.has(high), false);
  const hidden = {};
  onFirstSight(hidden, () => calls.push("hidden"));
  report([entry(hidden, true, 500), entry(hidden, false, 0)]);
  assert.equal(observed.has(hidden), true);
  assert.deepEqual(calls, ["high", "low"]);
  report([entry(low, true, 400)]);
  report([entry(low, false, 900)]);
  assert.equal(sight.seen(), false);
  report([entry(low, true, 500), entry(high, true, 10)]);
  assert.deepEqual(calls, ["high", "low", "low"]);
});

test("without an observer everything counts as seen", async () => {
  const { onSight, onFirstSight } = await import("../webapp/adapter/sight.js");
  let calls = 0;
  assert.equal(onSight({}, () => calls++).seen(), true);
  onFirstSight({}, () => calls++);
  assert.equal(calls, 2);
});

test("reads go one at a time past a failure, and a write does not wait for them", async () => {
  const open = [];
  const transport = createTelegramTransport({
    telegram: { initData: "signed" },
    fetchImpl: (url) => new Promise((resolve, reject) => open.push({ url, reject, answer: (data) => resolve({ ok: true, status: 200, json: async () => ({ status: "ok", data }) }) }))
  });
  const bank = transport.paperBank();
  const quant = transport.quantBoard();
  const activity = transport.paperActivity();
  const saved = transport.setPaperBudget("50");
  await settle();
  assert.deepEqual(open.map(({ url }) => url), ["./trading/paper-budget", "./trading/paper-bank"]);
  open[0].answer({ budget: "50" });
  assert.deepEqual(await saved, { budget: "50" });

  open[1].reject(new TypeError("Load failed"));
  await assert.rejects(bank, /Load failed/);
  await settle();
  assert.equal(open.length, 3);
  open[2].answer({ complete: true });
  assert.deepEqual(await quant, { complete: true });
  await settle();
  assert.equal(open[3].url, "./trading/activity");
  open[3].answer([]);
  assert.deepEqual(await activity, []);
});
