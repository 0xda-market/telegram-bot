# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT
"""Single-owner OKX spot pilot. No HTTP listener, withdrawal or margin operations."""
import base64
import datetime
import fcntl
import hmac
import http.client
import json
import os
import re
import secrets
import socketserver
import sqlite3
import time
from decimal import Decimal as D, ROUND_DOWN
from urllib.parse import urlencode

PAIR = "BTC-USDT"


class Rejected(Exception):
    """Only explicit, definitive validation failures can release a pending request."""


def check(ok):
    if not ok:
        raise ValueError("unavailable")


def number(value):
    check(isinstance(value, str) and re.fullmatch(r"[0-9]{1,12}(?:\.[0-9]{1,16})?", value))
    return D(value)


def plain(value):
    return format(value, "f")


def api(route, params=None, write=False, public=False):
    params = params or {}
    method = "POST" if write else "GET"
    path = "/api/v5/" + route
    if params and not write:
        path += "?" + urlencode(params)
    body = json.dumps(params, separators=(",", ":")) if write else ""
    headers = {"Content-Type": "application/json"}
    if not public:
        stamp = datetime.datetime.now(datetime.UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        signature = hmac.digest(os.environ["LIVE_SECRET"].encode(), (stamp + method + path + body).encode(), "sha256")
        headers.update({"OK-ACCESS-KEY": os.environ["LIVE_KEY"],
                        "OK-ACCESS-PASSPHRASE": os.environ["LIVE_PASSPHRASE"],
                        "OK-ACCESS-TIMESTAMP": stamp, "OK-ACCESS-SIGN": base64.b64encode(signature).decode()})
    if write and route == "trade/order":
        headers["expTime"] = str(int(time.time() * 1000) + 5000)
    conn = http.client.HTTPSConnection("www.okx.com", timeout=4)
    try:
        conn.request(method, path, body, headers)
        response = conn.getresponse()
        check(response.status == 200)
        data = json.loads(response.read(1_000_000))
        if write and route == "trade/order" and data["code"] == "1":
            row, = data["data"]
            if (row.get("clOrdId") == params["clOrdId"] and row.get("ordId") == ""
                    and row["sCode"] in {"51000", "51008"}):
                raise Rejected(row["sCode"])
        check(data["code"] == "0")
        return data["data"]
    finally:
        conn.close()


class Pilot:
    def __init__(self, path, uid, chat, cap, exchange=api):
        self.db = sqlite3.connect(path)
        self.api, self.uid, self.chat, self.cap = exchange, uid, chat, number(cap)
        check(0 < self.cap <= 100 and all(re.fullmatch("[1-9][0-9]+", x) for x in (uid, chat)))
        self.quote = None
        self.next_quote = 0
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS owner(uid,chat,started);
            CREATE TABLE IF NOT EXISTS orders(id PRIMARY KEY,created,amount,request,result);
            CREATE TABLE IF NOT EXISTS events(id PRIMARY KEY,message,sent DEFAULT 0);
        """)
        with self.db:
            self.db.execute("INSERT INTO owner SELECT ?,?,? WHERE NOT EXISTS (SELECT 1 FROM owner)",
                            (uid, chat, int(time.time()*1000)))
        (owner,) = self.db.execute("SELECT * FROM owner")
        check(owner[:2] == (uid, chat))
        self.started = owner[2]

    def verify(self):
        row, = self.api("account/config")
        check(row["uid"] == self.uid and row["acctLv"] == "1" and row["enableSpotBorrow"] is False and
              set(row["perm"].split(",")) == {"read_only", "trade"})

    def balances(self):
        funding = self.api("asset/balances", {"ccy": "USDT"})
        account, = self.api("account/balance", {"ccy": "BTC,USDT"})
        amounts = {r["ccy"]: plain(number(r["availBal"])) for r in account["details"]}
        return dict(funding=next((plain(number(r["availBal"])) for r in funding if r["ccy"] == "USDT"), "0"),
                    usdt=amounts.get("USDT", "0"), btc=amounts.get("BTC", "0"))

    def pending(self):
        return self.db.execute("SELECT id,request FROM orders WHERE result IS NULL").fetchone()

    def remaining(self):
        rows = self.db.execute("SELECT amount FROM orders WHERE created>?", (time.time()-86400,))
        return max(D(0), self.cap - sum(D(r[0]) for r in rows))

    def prepare(self, action, amount):
        check(time.monotonic() >= self.next_quote)
        self.next_quote = time.monotonic() + 5
        self.quote = None
        check(action in ("buy", "sell", "fund") and not self.pending())
        budget = number(amount)
        check(0 < budget <= self.remaining() and budget.as_tuple().exponent >= -2)
        wallet = self.balances()
        key = secrets.token_hex(16)
        if action == "fund":
            check(budget <= D(wallet["funding"]))
            request = {"ccy": "USDT", "amt": amount, "from": "6", "to": "18", "clientId": key}
            summary = f"Funding → Trading · {amount} USDT"
        else:
            info, = self.api("public/instruments", {"instType": "SPOT", "instId": PAIR}, public=True)
            book, = self.api("market/books", {"instId": PAIR}, public=True)
            check(info["instId"] == PAIR and info["state"] == "live")
            check(0 <= time.time()*1000 - int(book["ts"]) < 5000)
            price = number(book["asks" if action == "buy" else "bids"][0][0])
            lot = number(info["lotSz"])
            size = (budget / price / lot).to_integral_value(rounding=ROUND_DOWN) * lot
            check(0 < number(info["minSz"]) <= size and price % number(info["tickSz"]) == 0)
            check(size * price <= D(wallet["usdt"]) if action == "buy" else size <= D(wallet["btc"]))
            request = dict(instId=PAIR, tdMode="cash", ordType="ioc", side=action,
                           sz=plain(size), px=plain(price), clOrdId=key)
            summary = f"{action.upper()} {plain(size)} BTC · IOC @ {plain(price)} · {plain(size*price)} USDT"
        code = f"{secrets.randbelow(1000000):06d}"
        self.quote = (key, code, time.monotonic()+60, amount, request, summary)
        return dict(id=key, summary=summary, code=code)

    def confirm(self, key, code):
        quote, self.quote = self.quote, None
        check(quote and quote[0] == key and secrets.compare_digest(quote[1], code))
        _, _, deadline, amount, request, summary = quote
        check(not self.pending() and D(amount) <= self.remaining() and time.monotonic() < deadline)
        # Commit before dispatch. Even a crash before the write requires reconciliation.
        with self.db:
            self.db.execute("INSERT INTO orders VALUES(?,?,?,?,NULL)", (key, time.time(), amount, json.dumps(request)))
            self.event(key, f"{summary} · очікуємо підтвердження OKX · {key}")
        try:
            self.api("asset/transfer" if "clientId" in request else "trade/order", request, write=True)
        except Rejected as error:
            message = f"{summary} · OKX відхилила запит ({error})"
            self.finish(key, message)
            return {"result": message}
        except Exception:
            print("OKX submission unknown", flush=True)
        return {"pending": key}

    def event(self, key, message):
        self.db.execute("INSERT OR IGNORE INTO events(id,message) VALUES(?,?)", (key, message))

    def reconcile(self):
        pending = self.pending()
        if not pending:
            return
        key, raw = pending
        req = json.loads(raw)
        if "clientId" in req:
            row, = self.api("asset/transfer-state", {"clientId": key})
            check(all(row[k] == req[k] for k in ("clientId", "ccy", "from", "to")))
            check(number(row["amt"]) == number(req["amt"]))
            if row["state"] not in ("success", "failed"):
                return
            message = f"Funding → Trading · {req['amt']} USDT · {row['state']}"
        else:
            row, = self.api("trade/order", {"instId": PAIR, "clOrdId": key})
            check(all(row[k] == req[k] for k in ("instId", "clOrdId", "side", "tdMode", "ordType")))
            if row["state"] not in ("filled", "canceled"):
                return
            size = number(row["accFillSz"])
            check(size <= number(req["sz"]) and (row["state"] != "filled" or size == number(req["sz"])))
            message = f"{req['side'].upper()} · {row['state']} · {plain(size)} BTC"
            if size:
                message += f" @ {plain(number(row['avgPx']))} USDT · fee {row['fee']} {row['feeCcy']}"
        self.finish(key, message)

    def finish(self, key, message):
        with self.db:
            self.db.execute("UPDATE orders SET result=? WHERE id=?", (message, key))
            self.db.execute("UPDATE events SET sent=1 WHERE id IN (?,?)", (key, key+"unknown"))
            self.event(key+"done", message + " · " + key)

    def deposits(self):
        for row in self.api("asset/deposit-history", {"ccy": "USDT", "limit": "100"}):
            if row["ccy"] == "USDT" and row["state"] == "2" and int(row["ts"]) >= self.started:
                with self.db:
                    self.event("deposit"+row["depId"], f"Депозит OKX · +{plain(number(row['amt']))} USDT")

    def run(self, chat, action, **args):
        check(chat == self.chat)
        if action == "ack":
            with self.db:
                self.db.execute("UPDATE events SET sent=1 WHERE id=?", (args["id"],))
            return {}
        self.verify()
        if action == "poll":
            for task in (self.reconcile, self.deposits):
                try:
                    task()
                except Exception:
                    print(f"OKX {task.__name__} unavailable", flush=True)
                    if task == self.reconcile and self.pending():
                        key = self.pending()[0]
                        with self.db:
                            self.event(key+"unknown", f"Статус невідомий · звірте з OKX · {key}")
            event = self.db.execute("SELECT id,message FROM events WHERE sent=0 ORDER BY rowid LIMIT 1").fetchone()
            return dict(id=event[0], message=event[1]) if event else {}
        if action == "wallet":
            last = self.db.execute("SELECT id,result FROM orders ORDER BY rowid DESC LIMIT 1").fetchone()
            return dict(**self.balances(), remaining=plain(self.remaining()), last=last)
        if action == "confirm":
            return self.confirm(args["id"], args["code"])
        return self.prepare(action, args["amount"])


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(3)
        try:
            data = self.server.pilot.run(**json.loads(self.rfile.readline(2048)))
            reply = {"data": data}
        except Exception:
            reply = {"error": "unavailable"}
        try:
            self.wfile.write(json.dumps(reply).encode()+b"\n")
        except BrokenPipeError:
            pass


if __name__ == "__main__":
    env = os.environ
    check(env["LIVE_ENABLED"] == "yes")
    os.umask(0o077)
    lock = open("/state/worker.lock", "a")
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    pilot = Pilot("/state/live.db", env["LIVE_UID"], env["LIVE_CHAT"], env["LIVE_CAP_USDT"])
    pilot.verify()
    path = "/run/live/worker.sock"
    if os.path.exists(path):
        os.unlink(path)
    with socketserver.UnixStreamServer(path, Handler) as server:
        server.pilot = pilot
        server.serve_forever()
