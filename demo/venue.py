# © 2026 aiaiaiai · aiaiaiai.org
"""Private trading calls are confined to one dedicated OKX demo account."""
import base64
import datetime
import hashlib
import hmac
import http.client
import json
import re
import time
from decimal import Decimal as D, ROUND_DOWN
from urllib.parse import urlencode


# OKX discards an order request that it has not processed by this deadline.
ORDER_EXPIRY_MS = 5000


class Missing(ValueError):
    """OKX answered that the order does not exist. Any other failure proves nothing."""


def require(condition, reason="invalid_evidence"):
    if not condition:
        raise ValueError(reason)


def now():
    return time.time_ns() // 1_000_000


def one(rows):
    require(len(rows) == 1)
    return rows[0]


def down(value, step):
    return (value / step).to_integral_value(rounding=ROUND_DOWN) * step


def call(host, method, path, body, headers):
    # No redirects, environment proxies, or implicit retries of writes.
    conn = http.client.HTTPSConnection(host, timeout=4)
    try:
        conn.request(method, path, body, headers)
        response = conn.getresponse()
        require(response.status == 200, "upstream")
        return json.loads(response.read(2_000_000))
    finally:
        conn.close()


class Venue:
    def __init__(self, env):
        self.env = env
        self.inst = env["DEMO_SYMBOL"]
        require(re.fullmatch("[A-Z0-9]+-USDT-SWAP", self.inst))
        self.host = "www.okx.com"

    def api(self, route, *, private=True, post=False, batch=None, **params):
        require(not post or private)
        method = "POST" if post else "GET"
        path = "/api/v5/" + route
        body = json.dumps(batch or params, separators=(",", ":")) if post else ""
        if params and not post:
            path += "?" + urlencode(params)
        headers = {"Content-Type": "application/json"}
        if private:
            stamp = datetime.datetime.now(datetime.UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")
            mac = hmac.digest(self.env["DEMO_SECRET"].encode(), (stamp + method + path + body).encode(), hashlib.sha256)
            headers.update({"OK-ACCESS-KEY": self.env["DEMO_KEY"],
                            "OK-ACCESS-PASSPHRASE": self.env["DEMO_PASSPHRASE"],
                            "OK-ACCESS-TIMESTAMP": stamp, "x-simulated-trading": "1",
                            "OK-ACCESS-SIGN": base64.b64encode(mac).decode()})
        if post and route == "trade/order":
            headers["expTime"] = str(now() + ORDER_EXPIRY_MS)
        doc = call(self.host, method, path, body, headers)
        if not post and doc["code"] == "51603":
            raise Missing("order_missing")
        require(doc["code"] == "0" and isinstance(doc["data"], list), "upstream")
        if post:
            require(one(doc["data"])["sCode"] == "0", "order_unknown")
        return doc["data"]

    def lookup(self, p, history=False):
        key = "history" if history else "current"
        route = "public-subpositions-history" if history else "public-current-subpositions"
        cursor = p.get(key, "")
        rows = self.api("copytrading/" + route, private=False, instType="SWAP",
                        uniqueCode=p["trader"], limit="100", **({"after": cursor} if cursor else {}))
        p[key] = rows[-1]["subPosId"] if len(rows) == 100 else ""
        matches = [r for r in rows if r["subPosId"] == p["lead"]]
        if not matches:
            return None
        row = one(matches)
        side = row["posSide"]
        size = D(row["subPos"])
        require(size.is_finite() and size != 0)
        if side == "net":
            side = "long" if size > 0 else "short"
        require((row["uniqueCode"], row["instId"], side) == (p["trader"], self.inst, p["side"]))
        require(row["openTime"] == p.setdefault("opened", row["openTime"]))
        p[key] = ""
        if history:
            require(int(p["opened"]) <= int(row["closeTime"]) <= now())
            p["leader_closed"] = row["closeTime"]
            return "closed"
        p.update(lead_price=row["openAvgPx"], lead_size=str(abs(size)))
        return "current"

    def account(self):
        cfg = one(self.api("account/config"))
        require(cfg["uid"] == self.env["DEMO_UID"] and cfg["posMode"] == "net_mode", "account")
        require("withdraw" not in cfg["perm"] and "trade" in cfg["perm"], "account")
        return cfg["uid"]

    def positions(self):
        return [r for r in self.api("account/positions") if D(r["pos"]) != 0]

    def stops(self):
        return self.api("trade/orders-algo-pending", ordType="conditional")

    def preview(self, p, policy):
        self.account()
        require(not self.positions() and not self.api("trade/orders-pending") and not self.stops(), "busy")
        info = one(self.api("account/instruments", instType="SWAP", instId=self.inst))
        require(info["state"] == "live" and info["ctType"] == "linear" and
                info["ctValCcy"] == self.inst.split("-")[0] and info["settleCcy"] == "USDT")
        lev = one(self.api("account/leverage-info", instId=self.inst, mgnMode="isolated"))
        require(D(lev["lever"]) == 1, "leverage")
        available = D(one(one(self.api("account/balance", ccy="USDT"))["details"])["availBal"])
        rates = one(self.api("account/trade-fee", instType="SWAP", instFamily=info["instFamily"]))
        if rates.get("feeGroup"):
            rate = one([g for g in rates["feeGroup"] if g["groupId"] == info["groupId"]])["taker"]
        else:
            rate = rates["takerU"]
        fee = abs(D(rate))
        require(self.lookup(p) and D(p["lead_price"]) > 0, "missing")
        q = one(self.api("market/ticker", private=False, instId=self.inst))
        require(0 <= now() - int(q["ts"]) <= policy["quote_ms"], "stale")
        require(0 <= now() - int(p["opened"]) <= policy["signal_ms"], "stale")
        sign = 1 if p["side"] == "long" else -1
        price = D(q["askPx" if sign == 1 else "bidPx"])
        tick, unit = D(info["tickSz"]), D(info["ctVal"]) * D(info.get("ctMult") or "1")
        require(price > 0 and tick > 0 and unit > 0 and D(info["lotSz"]) > 0)
        require(abs(price / D(p["lead_price"]) - 1) * 10000 <= policy["drift_bps"], "drift")
        margin = D(p["margin"])
        size = down(margin / (price * unit), D(info["lotSz"]))
        require(size >= D(info["minSz"]) and size > 0, "minimum")
        stop = down(price * (1 - sign * policy["stop_bps"] / D(10000)), tick)
        require(stop > 0 and 0 < sign * (price - stop) < price / 5)
        # Stress exit at an additional adverse slippage allowance.
        stressed = stop * (1 - sign * policy["slip_bps"] / D(10000))
        costs = (price + stressed) * unit * size * fee
        loss = abs(price - stressed) * unit * size + costs
        require(loss <= policy["loss"] and margin + costs <= available, "risk")
        return dict(price=str(price), size=format(size, "f"), stop=format(stop, "f"),
                    notional=str(price * unit * size), loss=str(loss), costs=str(costs),
                    unit=str(unit), ts=q["ts"], available=str(available))

    def enter(self, p):
        buy = p["side"] == "long"
        return one(self.api("trade/order", post=True, instId=self.inst, tdMode="isolated",
                            side="buy" if buy else "sell", ordType="fok", px=p["price"],
                            sz=p["size"], clOrdId=p["entry"], attachAlgoOrds=[{
                                "attachAlgoClOrdId": p["guard"], "slTriggerPx": p["stop"],
                                "slOrdPx": "-1", "slTriggerPxType": "mark"}]))["ordId"]

    def order(self, client):
        return one(self.api("trade/order", instId=self.inst, clOrdId=client))

    def cancel(self, order):
        self.api("trade/cancel-order", post=True, instId=self.inst, ordId=order["ordId"])

    def exit(self, p, size, client):
        return one(self.api("trade/order", post=True, instId=self.inst, tdMode="isolated",
                            side="sell" if p["side"] == "long" else "buy",
                            sz=format(size, "f"), reduceOnly=True, ordType="market", clOrdId=client))["ordId"]

    def cancel_stop(self, algo):
        # The cancel-algos endpoint takes an array. Never cancel by symbol.
        self.api("trade/cancel-algos", post=True, batch=[dict(instId=self.inst, algoId=algo["algoId"])])
