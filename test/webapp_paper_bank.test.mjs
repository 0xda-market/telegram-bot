import assert from "node:assert/strict";
import test from "node:test";
import { mountPaperBank } from "../webapp/adapter/paper-bank.js";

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

test("renders a shared paper bank separately from the signed account budget, then saves the authoritative amount", async () => {
  let budget = "100";
  const writes = [];
  const root = mountPaperBank({ document, locale: "en_US", transport: {
    async paperBank() { return { equity: "102.9", return: "0.029" }; },
    async paperBudget() { return { budget, position_count: 1, active_positions: [{ instrument: "BTC", side: "long", margin: "20", planned_loss: "2" }] }; },
    async setPaperBudget(value) { writes.push(value); budget = "125.50"; return { budget }; }
  } });
  await settle();
  assert.match(root.text(), /Shared strategy simulation.*102\.9 USDT.*2\.9%.*Current budget: 100 USDT.*BTC · LONG/);
  const input = root.find("input");
  const submit = () => root.find("form").events.submit({ preventDefault() {} });
  input.value = "9";
  await submit();
  assert.deepEqual(writes, []);
  input.value = "125,5";
  await submit();
  assert.deepEqual(writes, ["125.5"]);
  assert.match(root.text(), /Budget saved.*Current budget: 125\.5 USDT/);
});

test("ambiguous write is not retried and a separate failing bank does not stop budget display", async () => {
  let writes = 0;
  const root = mountPaperBank({ document, locale: "en_US", transport: {
    async paperBank() { throw new Error("unavailable"); },
    async paperBudget() { return { budget: "100" }; },
    async setPaperBudget() { writes++; throw new Error("timeout"); }
  } });
  await settle();
  assert.match(root.text(), /Data temporarily unavailable.*Current budget: 100 USDT.*Plan data unavailable/);
  const input = root.find("input");
  input.value = "200";
  const submit = () => root.find("form").events.submit({ preventDefault() {} });
  await submit();
  await submit();
  assert.equal(writes, 1);
  assert.equal(input.disabled, true);
  assert.match(root.text(), /Save not confirmed/);
});

test("plan refresh preserves a draft budget", async () => {
  let positions = [];
  const root = mountPaperBank({ document, locale: "en", transport: {
    async paperBank() { return {}; },
    async paperBudget() { return { budget: "100", active_positions: positions, position_count: positions.length }; }
  } });
  await settle();
  root.find("input").value = "145";
  positions = [{ instrument: "BTC", side: "short" }];
  await root.events.planschange();
  assert.equal(root.find("input").value, "145");
  assert.match(root.text(), /BTC · SHORT/);
});
