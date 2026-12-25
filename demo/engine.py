# © 2026 aiaiaiai · aiaiaiai.org
"""One writer process per dedicated demo account. Commit intent before I/O."""
import json
import re
import secrets
import sqlite3
from decimal import Decimal as D
from venue import Missing, now, require, one

# Outlasts the order expiry with room for clock skew: a missing order can no longer appear.
MISSING_GRACE_MS = 15000


def token():
    return secrets.token_hex(12)


def policy(env):
    keys = "quote_ms signal_ms drift_bps stop_bps slip_bps loss total_loss alert_ms ttl_ms"
    values = {k: int(env["DEMO_" + k.upper()]) for k in keys.split()}
    require(all(v > 0 for v in values.values()))
    require(values["loss"] <= values["total_loss"] <= 50)
    require(max(values[k] for k in ("drift_bps", "stop_bps", "slip_bps")) < 1500)
    return values


class Engine:
    def __init__(self, path, venue, limits):
        self.db = sqlite3.connect(path, timeout=5)
        self.db.row_factory = sqlite3.Row
        self.v, self.limits = venue, limits
        self.db.executescript("""
          PRAGMA journal_mode=WAL;
          CREATE TABLE IF NOT EXISTS previews(id TEXT PRIMARY KEY, owner TEXT, terms TEXT);
          CREATE TABLE IF NOT EXISTS copies(
            id TEXT PRIMARY KEY, owner TEXT, opening TEXT UNIQUE, data TEXT,
            active INTEGER, manual INTEGER DEFAULT 0, revision INTEGER DEFAULT 1,
            delivered INTEGER DEFAULT 0);
          CREATE UNIQUE INDEX IF NOT EXISTS slot ON copies(active) WHERE active=1;
          CREATE TABLE IF NOT EXISTS events(id TEXT, at INTEGER, snapshot TEXT);
        """)

    def row(self, sql, *args):
        return self.db.execute(sql, args).fetchone()

    def funds(self):
        results = [D(json.loads(r[0])["net"]) for r in self.db.execute("SELECT data FROM copies WHERE active=0")]
        return min(D(50), D(50) + sum(results)), sum(-x for x in results if x < 0)

    def budget(self, p):
        free, lost = self.funds()
        require(not self.row("SELECT 1 FROM copies WHERE active=1"), "busy")
        require(D(p["margin"]) + D(p["costs"]) <= free and
                lost + D(p["loss"]) <= self.limits["total_loss"], "risk")
        return str(min(free, D(p["available"])))

    def preview(self, owner, signal, margin):
        require(signal["instrument"] == self.v.inst and signal["side"] in ("long", "short"), "instrument")
        # Keep the pilot's existing minimum/maximum, accepting exact cents between them.
        require(type(margin) in (str, int) and re.fullmatch(r"[0-9]{1,2}(?:\.[0-9]{1,2})?", str(margin)), "margin")
        require(D(5) <= D(margin) <= D(20), "margin")
        p = dict(id=token(), owner=owner, margin=str(margin), symbol=self.v.inst,
                 trader=signal["unique_code"], lead=str(signal["sub_position_id"]),
                 account=self.v.env["DEMO_UID"], side=signal["side"], policy=self.limits,
                 observed=signal["observed_at"], opened=signal["opened"], mode="demo", state="preview")
        require(p["observed"] and p["opened"] and p["lead"].isdigit(), "missing")
        p.update(self.v.preview(p, self.limits))
        p.update(free=self.budget(p), expires=now() + self.limits["ttl_ms"])
        with self.db:
            self.db.execute("DELETE FROM previews WHERE json_extract(terms,'$.expires')<?", (now(),))
            self.db.execute("INSERT INTO previews VALUES(?,?,?)", (p["id"], owner, json.dumps(p)))
        return p

    def approve(self, owner, key, chat, message):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            existing = self.row("SELECT data FROM copies WHERE owner=? AND id=?", owner, key)
            if existing:
                return json.loads(existing[0])
            row = self.row("DELETE FROM previews WHERE owner=? AND id=? RETURNING terms", owner, key)
            require(row, "expired")
            p = json.loads(row[0])
            require(p["expires"] > now() and p["policy"] == self.limits, "expired")
            self.budget(p)
            p.update(state="queued", approved=now(), chat=chat, message=message,
                     entry=token(), guard=token(), exits=[], fills={}, reserved=str(D(p["margin"]) + D(p["costs"])))
            opening = json.dumps([p["account"], p["trader"], p["lead"]])
            self.db.execute("INSERT INTO copies(id,owner,opening,data,active) VALUES(?,?,?,?,1)",
                            (key, owner, opening, json.dumps(p)))
            self.audit(p)
            return p

    def audit(self, p):
        self.db.execute("INSERT INTO events VALUES(?,?,?)", (p["id"], now(), json.dumps(p)))

    def save(self, p):
        with self.db:
            self.db.execute("UPDATE copies SET data=?,active=?,revision=revision+1 WHERE id=?",
                            (json.dumps(p), int(p["state"] != "flat"), p["id"]))
            self.audit(p)

    def manual(self, owner, key):
        with self.db:
            require(self.db.execute("UPDATE copies SET manual=1 WHERE owner=? AND id=? AND active=1",
                                    (owner, key)).rowcount, "expired")

    def tick(self, paused=False):
        row = self.row("SELECT * FROM copies WHERE active=1")
        if not row:
            return
        p = json.loads(row["data"])
        before = json.dumps(p)
        try:
            if row["manual"]:
                p.setdefault("reason", "manual")
            if p["state"] == "queued":
                if paused or p.get("reason"):
                    return self.flat(p, "cancelled")
                self.prepare(p)
            else:
                require(p["account"] == self.v.account() and p["symbol"] == self.v.inst)
                self.reconcile(p)
            p.pop("error", None)
        except Exception as exc:
            if p["state"] == "queued":
                return self.flat(p, "rejected")
            p.update(error=type(exc).__name__, state="blocked", protected=False)
        if json.dumps(p) != before:
            self.save(p)

    def flat(self, p, reason):
        p.update(state="flat", reason=reason, net="0", reserved="0", finished=now())
        self.save(p)

    def prepare(self, p):
        require(p["account"] == self.v.env["DEMO_UID"] and p["symbol"] == self.v.inst)
        require(p["policy"] == self.limits)
        fresh = self.v.preview(p, self.limits)
        require(all(p[k] == fresh[k] for k in ("price", "size", "unit", "stop", "loss", "costs")))
        require(0 <= now() - int(fresh["ts"]) <= self.limits["quote_ms"])
        require(p["expires"] > now() and not self.row("SELECT manual FROM copies WHERE id=?", p["id"])[0])
        p.update(state="entry_pending", submitted=now())
        self.save(p)
        p["ord"] = self.v.enter(p)

    def leader(self, p):
        try:
            if self.v.lookup(p):
                p.pop("missing_since", None)
                return
            if self.v.lookup(p, history=True):
                p.update(reason="leader", detected=now())
                return
        except Exception:
            pass
        p.setdefault("missing_since", now())
        p["state"] = "close_pending"
        if now() - p["missing_since"] >= p["policy"]["alert_ms"]:
            p["state"] = "blocked"

    def submitted(self, attempt, client):
        """The order, or None once OKX confirms that an unfilled attempt never became one."""
        try:
            return self.v.order(client)
        except Missing:
            require(not D(attempt.get("filled") or 0))
            require(now() - attempt["submitted"] >= MISSING_GRACE_MS, "order_unknown")
            return None

    def trades(self, p):
        rows = self.v.api("trade/fills-history", instType="SWAP", instId=self.v.inst,
                          begin=str(p["submitted"] - 1000), limit="100")
        require(len(rows) < 100)
        return rows

    def reconcile(self, p):
        entry = self.submitted(p, p["entry"])
        if not entry:
            # Free the slot only when the whole account agrees that nothing was opened.
            require(not self.v.positions() and not self.v.api("trade/orders-pending") and
                    not self.v.stops() and not self.trades(p))
            p.update(state="flat", reason="rejected", reserved="0", net="0", finished=now())
            return
        require(entry["ordId"] == p.setdefault("ord", entry["ordId"]))
        filled = D(entry["accFillSz"])
        p.update(filled=str(filled), average=entry["avgPx"])
        if entry["state"] not in ("filled", "canceled"):
            self.v.cancel(entry)
            entry = self.v.order(p["entry"])
            require(entry["state"] in ("canceled", "filled") and entry["ordId"] == p["ord"])
            filled = D(entry["accFillSz"])
            p.update(filled=str(filled), average=entry["avgPx"])
        require(0 <= filled <= D(p["size"]))
        positions = self.v.positions()
        try:
            stops = self.v.stops()
        except Exception:
            # The independent account and order checks below still have to
            # prove ownership before an emergency reduce-only exit.
            if not positions:
                raise
            p.setdefault("reason", "protection_unverified")
            stops = []
        require(all(s.get("algoClOrdId") == p["guard"] and s["instId"] == self.v.inst for s in stops))
        if p["exits"]:
            last = p["exits"][-1]
            order = self.submitted(last, last["client"])
            if order:
                require(order["ordId"] == last.setdefault("ord", order["ordId"]))
                if order["state"] not in ("filled", "canceled"):
                    p["state"] = "exit_pending"
                    return
                last["filled"] = order["accFillSz"]
            else:
                # Not an attempt on the exchange, so it does not use up a retry. Events keep the record.
                p["exits"].pop()
        if not positions:
            require(not self.v.api("trade/orders-pending"))
            if not filled:
                if stops:
                    self.v.cancel_stop(one(stops))
                    return
                p.update(state="flat", reason="unfilled", reserved="0", net="0", finished=now())
                return
            # A lagging positions snapshot cannot justify removing protection.
            self.settle(p, stops)
            return
        pos = one(positions)
        size = abs(D(pos["pos"]))
        expected = filled - sum(D(e["filled"]) for e in p["exits"])
        require(pos["instId"] == self.v.inst and pos["mgnMode"] == "isolated" and
                (D(pos["pos"]) > 0) == (p["side"] == "long") and size == expected)
        require(pos["posId"] == p.setdefault("position", pos["posId"]))
        p["remaining"] = str(size)
        p["state"] = "open"
        liq = D(pos.get("liqPx") or 0)
        distance_ok = not liq or (liq < D(p["stop"]) if p["side"] == "long" else liq > D(p["stop"]))
        p["protected"] = bool(distance_ok and len(stops) == 1 and stops[0]["state"] == "live" and
                              D(stops[0]["sz"]) == size and D(stops[0]["slTriggerPx"]) == D(p["stop"])
                              and stops[0]["side"] == ("sell" if p["side"] == "long" else "buy"))
        if not p["protected"] or filled < D(p["size"]):
            p.setdefault("reason", "protection_or_partial")
        else:
            p["algo"] = stops[0]["algoId"]
        if self.row("SELECT manual FROM copies WHERE id=?", p["id"])[0]:
            p.setdefault("reason", "manual")
        if not p.get("reason"):
            self.leader(p)
        if p.get("reason"):
            require(len(p["exits"]) < 3)
            last = dict(client=token(), submitted=now())
            p["exits"].append(last)
            p["state"] = "exit_pending"
            self.save(p)
            last["ord"] = self.v.exit(p, size, last["client"])

    def settle(self, p, stops):
        p.update(state="settling", remaining="0")
        trades = self.trades(p)
        allowed = {p["ord"], *(e["ord"] for e in p["exits"])}
        if any(t["ordId"] not in allowed for t in trades):
            guard = one(self.v.api("trade/order-algo", algoClOrdId=p["guard"]))
            allowed.update(guard.get("ordIdList", []))
            if guard.get("ordId"):
                allowed.add(guard["ordId"])
        for t in trades:
            require(t["ordId"] in allowed and t["feeCcy"] == "USDT")
            p["fills"][t["tradeId"]] = t
        total = D(0)
        amount = D(0)
        fees = D(0)
        for t in p["fills"].values():
            sign = 1 if t["side"] == "sell" else -1
            amount += sign * D(t["fillSz"])
            total += sign * D(t["fillSz"]) * D(p["unit"]) * D(t["fillPx"])
            fees += D(t["fee"])
        if amount or not p["fills"]:
            return
        require(sum(D(t["fillSz"]) for t in p["fills"].values() if t["ordId"] == p["ord"]) == D(p["filled"]))
        if stops:
            self.v.cancel_stop(one(stops))
            return
        bills = self.v.api("account/bills", instType="SWAP", instId=self.v.inst,
                           begin=str(p["submitted"] - 1000), limit="100")
        require(len(bills) < 100 and all(t["billId"] in {b["billId"] for b in bills} for t in p["fills"].values()))
        funding = sum(D(b["balChg"]) for b in bills if b["type"] == "8" and b["ccy"] == "USDT")
        p["exit_price"] = str(sum(D(t["fillPx"]) * D(t["fillSz"]) for t in p["fills"].values()
                                  if t["ordId"] != p["ord"]) / D(p["filled"]))
        p.update(net=str(total + fees + funding), fees=str(fees), gross=str(total), funding=str(funding),
                 state="flat", reserved="0", finished=now(), protected=False)
        p.setdefault("reason", "stop")
