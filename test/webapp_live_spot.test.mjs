// © 2026 aiaiaiai · aiaiaiai.org
// SPDX-License-Identifier: MIT
import test from "node:test";
import assert from "node:assert/strict";
import { mountLiveSpot } from "../webapp/adapter/live-spot.js";

function createElement(tag) {
  return { tag, children: [], setAttribute() {}, focus() {},
    append(...items) { this.children.push(...items); },
    replaceChildren(...items) { this.children = items; },
    all() { return [this, ...this.children.flatMap(el => el.all())]; }
  };
}

test("stop stays available while an order is unresolved and hides entries while it runs", async () => {
  const calls = [];
  let stopping = false;
  const root = mountLiveSpot({ createElement }, { async liveSpot(body) {
    calls.push(body);
    return body.action === "stop" ? { id: "fixed", summary: "STOP" }
      : body.action === "release" ? { id: "key", summary: "BUY" }
      : { remaining: "0", btc: "1", usdt: "0", funding: "0", last: ["key", null], stopping };
  } }, "en");
  const find = text => root.all().find(el => el.textContent === text);
  const stop = "Stop: sell BTC and return all to Funding";
  await find("Refresh balance").onclick();
  assert.equal(find("Buy BTC"), undefined);
  await find(stop).onclick();
  assert.ok(find("Confirm with real funds"));
  assert.deepEqual(calls.at(-1), { action: "stop" });
  stopping = true;
  await find("Back").onclick();
  await find("I checked OKX: not executed").onclick();
  assert.deepEqual(calls.at(-1), { action: "release", id: "key" });
  assert.equal(find("Confirm with real funds"), undefined);
  assert.ok(find("Close as not executed"));
  await find("Back").onclick();
  assert.equal(find(stop), undefined);
  assert.equal(find("Buy BTC"), undefined);
});

test("live review requires a code and a lost response never retries", async () => {
  const calls = [];
  const root = mountLiveSpot({ createElement }, { async liveSpot(body) {
    calls.push(body);
    if (body.action === "wallet") return { remaining: "15", btc: "0", usdt: "15", funding: "0" };
    if (body.action === "buy") return { id: "fixed", summary: "BUY BTC" };
    throw new Error("lost");
  } }, "uk");
  const click = text => root.all().find(el => el.textContent === text).onclick();
  const input = () => root.all().find(el => el.tag === "input");
  await click("Оновити баланс");
  input().value = "10,5";
  await click("Купити BTC");
  input().value = "12";
  await click("Підтвердити за реальні кошти");
  assert.equal(calls.length, 2);
  input().value = "001234";
  await click("Підтвердити за реальні кошти");
  assert.equal(input(), undefined);
  assert.deepEqual(calls, [{ action: "wallet" }, { action: "buy", amount: "10.5" },
    { action: "confirm", id: "fixed", code: "001234" }]);
});
