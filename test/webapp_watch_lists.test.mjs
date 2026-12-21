import assert from "node:assert/strict";
import test from "node:test";
import { mountWatchLists } from "../webapp/adapter/watch-lists.js";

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

test("lazy independent lists distinguish unknown, zero and unconfirmed closes", async () => {
  let reads = 0;
  const root = mountWatchLists({ document, locale: "uk_UA", transport: {
    async watchedTraders() {
      reads++;
      if (reads === 1) throw new Error("down");
      return [
        { unique_code: "AAA", label: "<b>Name</b>", open_positions: "0", last_complete_read_at: "2026-12-01T10:00:00Z" },
        { unique_code: "BBB", open_positions: "0" }
      ];
    },
    async watchedPositions() { return [{ unique_code: "AAA", instrument: "BTC", side: "long", status: "close_unconfirmed" }]; }
  } });
  assert.equal(reads, 0);
  root.open = true;
  root.events.toggle();
  root.events.toggle();
  await settle();
  assert.equal(reads, 1);
  assert.match(root.text(), /Не вдалося отримати дані.*BTC · LONG.*Закриття не підтверджено/);
  await root.find("button").events.click();
  assert.match(root.text(), /<b>Name<\/b>.*Відкритих позицій: 0.*10:00 UTC.*BBB.*Відкритих позицій: —/);
  assert.doesNotMatch(root.text(), /Не вдалося/);
});

test("only confirmed empty arrays show the empty state", async () => {
  const root = mountWatchLists({ document, locale: "en_US", transport: {
    async watchedTraders() { return []; },
    async watchedPositions() { return null; }
  } });
  root.open = true;
  root.events.toggle();
  await settle();
  assert.match(root.text(), /Traders · 0.*No subscriptions yet.*Individual positions.*Could not load data/);
});
