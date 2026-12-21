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

function byText(el, label) {
  return el.textContent === label ? el : el.children.map(child => byText(child, label)).find(Boolean);
}
const code = "0123456789ABCDEF";

test("follow from OKX, ignore a second click and require explicit unfollow confirmation", async () => {
  let watching = false;
  const writes = [];
  const root = mountWatchLists({ document, locale: "en_US", transport: {
    async watchedTraders() { return watching ? [{ unique_code: code }] : []; },
    async watchedPositions() { return []; },
    async tradingLeaders() { return { traders: [{ unique_code: code, nickname: "Trader" }] }; },
    async setTraderWatch(id, following) {
      writes.push([id, following]);
      watching = following;
      return { unique_code: id, following };
    }
  } });
  root.open = true;
  root.events.toggle();
  await settle();
  await byText(root, "Top 20 OKX by return").events.click();
  const follow = byText(root, "Follow").events.click;
  await Promise.all([follow(), follow()]);
  assert.deepEqual(writes, [[code, true]]);
  byText(root, "Unfollow").events.click();
  byText(root, "Cancel").events.click();
  assert.equal(writes.length, 1);
  byText(root, "Unfollow").events.click();
  await byText(root, "Confirm unfollow").events.click();
  assert.deepEqual(writes, [[code, true], [code, false]]);
  assert.match(root.text(), /Traders · 0/);
});

test("lost response reloads server state once, history preserves null and zero across pages", async () => {
  let writes = 0;
  const cursors = [];
  const root = mountWatchLists({ document, locale: "en", transport: {
    async watchedTraders() { return writes ? [{ unique_code: code }] : []; },
    async watchedPositions() { return []; },
    async setTraderWatch() { writes++; throw new Error("timeout"); },
    async traderHistory(id, before) {
      cursors.push(before);
      return { trader_code: id, summary: { trades_measured: 1, trades_closed: 2, average_return: "0.024" },
        trades: [{ instrument: before ? "ETH" : "BTC", follower_return: before ? "0" : null }],
        next_before: before ? null : "older" };
    }
  } });
  root.open = true;
  root.events.toggle();
  await settle();
  root.find("input").value = code;
  root.find("form").events.submit({ preventDefault() {} });
  await byText(root, "Follow").events.click();
  assert.equal(writes, 1);
  assert.match(root.text(), /Change not confirmed.*Unfollow/);
  const history = root.find("li").find("details");
  history.open = true;
  history.events.toggle();
  await settle();
  await byText(history, "Older trades").events.click();
  assert.deepEqual(cursors, [undefined, "older"]);
  assert.match(history.text(), /1 \/ 2.*2.40%.*BTC.*Not measured.*ETH.*0.00%/);
});
