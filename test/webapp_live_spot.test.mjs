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
