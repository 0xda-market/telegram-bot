# © 2026–2027 aiaiaiai · aiaiaiai.org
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
CENT = D("0.01")
# Only classify explicit validation failures on the original write. Lookup errors,
# duplicate IDs and missing history cannot prove that no funds moved.
# Rate limit, expired request, and a key, signature or IP that OKX does not accept.
REFUSED_AT_ENTRY = {"50011", "50030", "50036", "50037", "50119", "50120"} | {str(n) for n in range(50100, 50115)}
ORDER_REJECTIONS = REFUSED_AT_ENTRY | {
    "51000", "51005", "51006", "51007", "51008", "51010", "51015", "51020", "51021", "51022", "51024", "51116",
    "51120", "51121", "51122", "51127", "51131", "51136", "51137", "51138", "51155", "51203"}
TRANSFER_REJECTIONS = REFUSED_AT_ENTRY | {"58101", "58116", "58129", "58350"}
# Manual recovery window, deliberately shorter than the order and transfer history windows.
SETTLED, RELEASE_LIMIT = 60, 6 * 86400
# A stop gives up after this many requests or seconds and says what is left.
STEPS, PATIENCE = 20, 3600


class Rejected(Exception):
    """The venue definitively refused this write."""


class Unknown(ValueError):
    """OKX answered that it has no such request. Alone this is no proof that no funds moved."""


def check(ok):
    if not ok:
        raise ValueError("unavailable")


def number(value):
    check(isinstance(value, str) and re.fullmatch(r"[0-9]{1,12}(?:\.[0-9]{1,16})?", value))
    return D(value)


def floor(value, step):
    return (value / step).to_integral_value(rounding=ROUND_DOWN) * step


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
        check(response.status in (200, 400, 401, 429))
        data = json.loads(response.read(1_000_000))
        if write and route == "trade/order" and data["code"] == "1":
            row, = data["data"]
            if (row.get("clOrdId") == params["clOrdId"] and row.get("ordId") == ""
                    and row["sCode"] in ORDER_REJECTIONS):
                raise Rejected(row["sCode"])
        refusals = {"asset/transfer": TRANSFER_REJECTIONS, "trade/order": REFUSED_AT_ENTRY}
        if write and data["code"] in refusals.get(route, ()) and data.get("data") == []:
            raise Rejected(data["code"])
        check(response.status == 200)
        if write and route == "asset/transfer" and data["code"] == "58124":
            # OKX is processing the transfer. Acknowledge submission and reconcile by clientId.
            return []
        # An empty successful transfer lookup is only a candidate for owner review.
        # 58xxx errors include service failures and bad parameters.
        if not write and data.get("data") == []:
            if route == "trade/order" and data["code"] == "51603":
                raise Unknown("51603")
            if route == "asset/transfer-state" and data["code"] == "0":
                raise Unknown("empty")
        check(data["code"] == "0" and isinstance(data["data"], list))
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
            CREATE TABLE IF NOT EXISTS release_candidates(id TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS stops(id PRIMARY KEY,created,steps DEFAULT 0,result);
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

    def stopping(self):
        return self.db.execute("SELECT id,steps,created FROM stops WHERE result IS NULL").fetchone()

    def remaining(self):
        rows = self.db.execute("SELECT amount FROM orders WHERE created>?", (time.time()-86400,))
        return max(D(0), self.cap - sum(D(r[0]) for r in rows))

    def market(self, side):
        info, = self.api("public/instruments", {"instType": "SPOT", "instId": PAIR}, public=True)
        book, = self.api("market/books", {"instId": PAIR}, public=True)
        check(info["instId"] == PAIR and info["state"] == "live")
        check(0 <= time.time()*1000 - int(book["ts"]) < 5000)
        price = number(book["asks" if side == "buy" else "bids"][0][0])
        check(price > 0 and price % number(info["tickSz"]) == 0)
        return price, number(info["lotSz"]), number(info["minSz"])

    def order(self, key, side, size, price):
        return (dict(instId=PAIR, tdMode="cash", ordType="ioc", side=side,
                     sz=plain(size), px=plain(price), clOrdId=key),
                f"{side.upper()} {plain(size)} BTC · IOC @ {plain(price)} · {plain(size*price)} USDT")

    def prepare(self, action, amount=None, id=None):
        check(time.monotonic() >= self.next_quote)
        self.next_quote = time.monotonic() + 5
        self.quote = None
        if action == "release":
            key, summary = self.releasable(id)
            return self.offer(key, amount, "release", summary)
        check(action in ("buy", "sell", "fund", "stop") and not self.stopping())
        key = secrets.token_hex(16)
        if action == "stop":
            # An exit must stay possible with the cap spent or an earlier request unresolved.
            wallet = self.balances()
            request = None
            summary = f"СТОП · до 1 год без мінімальної ціни · весь доступний BTC (зараз {wallet['btc']}) → USDT · увесь доступний USDT Trading → Funding"
        else:
            check(not self.pending())
            budget = number(amount)
            check(0 < budget <= self.remaining() and budget.as_tuple().exponent >= -2)
            wallet = self.balances()
        if action == "fund":
            check(budget <= D(wallet["funding"]))
            request = {"ccy": "USDT", "amt": amount, "from": "6", "to": "18", "clientId": key}
            summary = f"Funding → Trading · {amount} USDT"
        elif action != "stop":
            price, lot, minimum = self.market(action)
            size = floor(budget / price, lot)
            check(0 < minimum <= size)
            check(size * price <= D(wallet["usdt"]) if action == "buy" else size <= D(wallet["btc"]))
            request, summary = self.order(key, action, size, price)
        return self.offer(key, amount, request, summary)

    def offer(self, key, amount, request, summary):
        code = f"{secrets.randbelow(1000000):06d}"
        self.quote = (key, code, time.monotonic()+60, amount, request, summary)
        return dict(id=key, summary=summary, code=code)

    def confirm(self, key, code):
        quote, self.quote = self.quote, None
        check(quote and quote[0] == key and secrets.compare_digest(quote[1], code))
        _, _, deadline, amount, request, summary = quote
        check(time.monotonic() < deadline)
        if request == "release":
            check(self.releasable(key) == (key, summary) and time.monotonic() < deadline)
            message = f"{summary} · закрито вручну як невиконаний"
            self.finish(key, message)
            return {"result": message}
        check(not self.stopping())
        if request is None:
            with self.db:
                self.db.execute("INSERT INTO stops(id,created) VALUES(?,?)", (key, time.time()))
            return {"pending": key}
        check(not self.pending() and D(amount) <= self.remaining())
        return self.submit(key, amount, request, summary)

    def acknowledge(self, key):
        # A later lookup miss cannot erase evidence of acceptance, even after restart.
        with self.db:
            self.db.execute("DELETE FROM release_candidates WHERE id=?", (key,))

    def releasable(self, key):
        row = self.db.execute("""
            SELECT request,created FROM orders WHERE id=? AND result IS NULL
            AND id IN (SELECT id FROM release_candidates)
        """, (key,)).fetchone()
        check(row and SETTLED <= time.time() - row[1] < RELEASE_LIMIT)
        req = json.loads(row[0])
        try:
            self.outcome(key, req)
        except Unknown as error:
            check(SETTLED <= time.time() - row[1] < RELEASE_LIMIT)
            size = f" {req['sz']} BTC @ {req['px']}" if "sz" in req else ""
            lookup = "порожня відповідь щодо переказу" if "clientId" in req else f"ордер не знайдено ({error})"
            resume = " · Стоп продовжиться автоматично" if self.stopping() else ""
            return key, f"{self.title(req)}{size} · OKX · {lookup} · {key}{resume}"
        check(False)

    def submit(self, key, amount, request, summary, stop=None):
        # Commit before dispatch. Even a crash before the write requires reconciliation.
        with self.db:
            self.db.execute("INSERT INTO orders VALUES(?,?,?,?,NULL)", (key, time.time(), amount, json.dumps(request)))
            self.db.execute("INSERT INTO release_candidates VALUES(?)", (key,))
            if stop:
                self.db.execute("UPDATE stops SET steps=steps+1 WHERE id=?", (stop,))
            else:
                self.event(key, f"{summary} · очікуємо підтвердження OKX · {key}")
        try:
            self.api("asset/transfer" if "clientId" in request else "trade/order", request, write=True)
        except Rejected as error:
            message = f"{summary} · OKX відхилила запит ({error})"
            self.finish(key, message)
            return {"result": message}
        except Exception:
            print("OKX submission unknown", flush=True)
        else:
            self.acknowledge(key)
        return {"pending": key}

    def advance(self):
        """One step of a confirmed stop: sell what the best bid takes, then return USDT to Funding."""
        stop = self.stopping()
        if not stop:
            return
        key, steps, created = stop
        if self.expired(key, created) or self.pending():
            return
        wallet = self.balances()
        btc, cash = D(wallet["btc"]), floor(D(wallet["usdt"]), CENT)
        if (btc or cash) and steps >= STEPS:
            return self.stopped(key, f"СТОП не завершено · у Trading лишилось {wallet['btc']} BTC "
                                     f"і {wallet['usdt']} USDT · повторіть або завершіть в OKX")
        size = D(0)
        if btc:
            price, lot, minimum = self.market("sell")
            size = floor(btc, lot)
            size = size if size >= minimum else D(0)
        if not size and not cash:
            dust = f" · у Trading лишилось {wallet['btc']} BTC, менше за мінімум OKX" if btc else ""
            return self.stopped(key, f"СТОП завершено · у Funding {wallet['funding']} USDT{dust}")
        step = secrets.token_hex(16)
        if size:
            request, summary = self.order(step, "sell", size, price)
        else:
            request = {"ccy": "USDT", "amt": plain(cash), "from": "18", "to": "6", "clientId": step}
            summary = f"Trading → Funding · {plain(cash)} USDT"
        if self.expired(key, created):
            return
        # An exit does not spend the cap.
        self.submit(step, "0", request, summary, stop=key)

    def expired(self, key, created):
        if 0 <= time.time() - created < PATIENCE:
            return False
        pending = self.pending()
        detail = f" · статус запиту {pending[0]} невідомий" if pending else ""
        self.stopped(key, f"СТОП не завершено · час вичерпано{detail} · перевірте залишки в OKX")
        return True

    def stopped(self, key, message):
        with self.db:
            self.db.execute("UPDATE stops SET result=? WHERE id=?", (message, key))
            self.event(key, message)

    def event(self, key, message):
        self.db.execute("INSERT OR IGNORE INTO events(id,message) VALUES(?,?)", (key, message))

    def reconcile(self):
        pending = self.pending()
        if not pending:
            return
        key, raw = pending
        message = self.outcome(key, json.loads(raw))
        if message:
            self.finish(key, message)

    def title(self, req):
        if "clientId" in req:
            return ("Funding → Trading" if req["from"] == "6" else "Trading → Funding") + f" · {req['amt']} USDT"
        return req["side"].upper()

    def outcome(self, key, req):
        """The message of a finished request, or None while OKX still works on it."""
        if "clientId" in req:
            row, = self.api("asset/transfer-state", {"clientId": key})
            check(all(row[k] == req[k] for k in ("clientId", "ccy", "from", "to")))
            self.acknowledge(key)
            check(number(row["amt"]) == number(req["amt"]))
            if row["state"] not in ("success", "failed"):
                return None
            return f"{self.title(req)} · {row['state']}"
        else:
            row, = self.api("trade/order", {"instId": PAIR, "clOrdId": key})
            check(all(row[k] == req[k] for k in ("instId", "clOrdId", "side", "tdMode", "ordType")))
            self.acknowledge(key)
            if row["state"] not in ("filled", "canceled"):
                return None
            size = number(row["accFillSz"])
            check(size <= number(req["sz"]) and (row["state"] != "filled" or size == number(req["sz"])))
            message = f"{self.title(req)} · {row['state']} · {plain(size)} BTC"
            if size:
                message += f" @ {plain(number(row['avgPx']))} USDT · fee {row['fee']} {row['feeCcy']}"
            return message

    def finish(self, key, message):
        with self.db:
            self.db.execute("DELETE FROM release_candidates WHERE id=?", (key,))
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
            tasks = [self.reconcile, self.deposits]
            if args.get("authorized") is True:
                tasks.insert(1, self.advance)
            elif self.stopping():
                self.stopped(self.stopping()[0], "СТОП не завершено · доступ відкликано · перевірте OKX")
            for task in tasks:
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
            return dict(**self.balances(), remaining=plain(self.remaining()), last=last,
                        stopping=bool(self.stopping()))
        if action == "confirm":
            return self.confirm(args["id"], args["code"])
        return self.prepare(action, **args)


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
