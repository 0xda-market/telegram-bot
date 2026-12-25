# © 2026 aiaiaiai · aiaiaiai.org
import json
import os
import tempfile
import unittest
from unittest.mock import patch
from decimal import Decimal as D
from pathlib import Path
from engine import MISSING_GRACE_MS
from service import Service, bind_pilot, run
from venue import Missing, Venue, now

LIMITS = dict(quote_ms=3000, signal_ms=90000, drift_bps=100, stop_bps=200,
              slip_bps=50, loss=1, total_loss=5, alert_ms=2000, ttl_ms=60000)
SIGNAL = dict(instrument="ETH-USDT-SWAP", side="long", unique_code="A"*16,
              opened=str(now()-1000), sub_position_id="123", observed_at="2026-12-22T10:00:00Z")


class Fake(Venue):
    def __init__(self):
        super().__init__(dict(DEMO_CHAT="1", DEMO_UID="10000", DEMO_SYMBOL=SIGNAL["instrument"]))
        self.lead = dict(subPosId="123", uniqueCode=SIGNAL["unique_code"], instId=self.inst,
                         openTime=SIGNAL["opened"], posSide="long", subPos="5", openAvgPx="2000")
        self.current = [self.lead]
        self.history = []
        self.writes = []
        self.live = False
        self.protection = True
        self.lose = False
        self.refuse = False
        self.refused = 0

    def api(self, route, **kw):
        if route.endswith("public-current-subpositions"):
            return self.current
        if route.endswith("public-subpositions-history"):
            return self.history
        if route == "account/config":
            return [dict(uid="10000", posMode="net_mode", perm="read,trade")]
        if route == "account/positions":
            return [dict(pos="10", posId="9", mgnMode="isolated", instId=self.inst, liqPx="100")] if self.live else []
        if route == "trade/orders-algo-pending":
            if self.live and self.protection:
                return [dict(instId=self.inst, algoClOrdId=self.guard, state="live", algoId="a",
                             sz="10", slTriggerPx="1960", side="sell")]
            return []
        if route == "trade/orders-pending":
            return []
        if route == "account/instruments":
            return [dict(state="live", ctType="linear", ctValCcy="ETH", settleCcy="USDT",
                         instFamily="ETH-USDT", ctVal="0.001", tickSz="0.01", lotSz="1", minSz="1")]
        if route == "account/leverage-info":
            return [dict(lever="1")]
        if route == "account/trade-fee":
            return [dict(takerU="-0.0005")]
        if route == "account/balance":
            return [dict(details=[dict(availBal="50")])]
        if route == "market/ticker":
            return [dict(askPx="2000", ts=str(now()))]
        if route == "trade/order":
            if kw.get("post"):
                if self.refuse:
                    self.refused += 1
                    raise ValueError("order_unknown")
                self.writes.append(kw)
                self.live = kw["side"] == "buy"
                if self.live:
                    self.guard = kw["attachAlgoOrds"][0]["attachAlgoClOrdId"]
                if self.lose:
                    self.lose = False
                    raise TimeoutError
            clients = [w["clOrdId"] for w in self.writes]
            if kw["clOrdId"] not in clients:
                raise Missing("order_missing")
            index = clients.index(kw["clOrdId"])
            return [dict(ordId=str(index), state="filled", accFillSz="10", avgPx="2000")]
        if route == "trade/order-algo":
            return [dict(ordId="1", ordIdList=["1"])]
        if route == "trade/fills-history":
            if not self.writes:
                return []
            rows = [dict(ordId=str(i), tradeId=str(i), billId=str(i), fillSz="10",
                         side=s, fillPx=str(2000+i*20), fee="-0.01", feeCcy="USDT")
                    for i, s in enumerate(["buy", "sell"])]
            return [*rows, rows[-1]]
        if route == "account/bills":
            return [dict(type="2", billId=str(i)) for i in range(2)] + [
                dict(type="8", billId="2", balChg="-0.01", ccy="USDT")]
        raise AssertionError(route)


class Demo(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = tmp.name + "/db"
        self.v = Fake()
        self.s = Service(self.path, self.v, LIMITS)
        self.addCleanup(lambda: self.s.db.close())

    def state(self):
        return self.s.rpc(dict(action="events", chat=1))

    def start(self):
        self.s.rpc(dict(action="login", chat=1, subject="ais"))
        p = self.s.preview("me", SIGNAL, 20)
        self.s.approve("me", p["id"], 1, 50)
        return p["id"]

    def test_identity(self):
        def rpc(action, **data):
            return self.s.rpc(dict(chat=1, owner="me", action=action, **data))
        with self.assertRaises(ValueError):
            rpc("connect")
        rpc("login", subject="ais")
        link = rpc("connect")
        rpc("bind", id=link["id"])
        with self.assertRaises(ValueError):
            rpc("bind", id=link["id"])
        with self.assertRaises(ValueError):
            self.s.rpc(dict(action="history", owner="another"))
        self.assertEqual(rpc("history"), [])

    def test_oauth_subject_and_code_replay(self):
        self.v.env.update(OKX_UID="4321", OKX_AUTH_PATH="/authorize", OKX_TOKEN_PATH="/token",
                          OKX_CLIENT_ID="client", OKX_CLIENT_SECRET="secret", OKX_READ_SCOPE="read",
                          OKX_REDIRECT="https://example.org/okx/callback")
        def rpc(action, **data):
            return self.s.rpc(dict(chat=1, owner="me", action=action, **data))
        rpc("login", subject="ais")
        with self.assertRaises(ValueError):
            rpc("login", subject="another")
        from urllib.parse import parse_qs, urlsplit
        state = parse_qs(urlsplit(rpc("connect")["url"]).query)["state"][0]
        with patch("service.call", side_effect=[dict(access_token="test", scope="read"),
                                                dict(code="0", data=[dict(uid="4321")])]):
            rpc("callback", state=state, code="proof")
        with self.assertRaises(ValueError):
            rpc("callback", state=state, code="proof")
        link = rpc("connect")
        self.assertEqual(link["suffix"], "4321")
        rpc("bind", id=link["id"])
        self.assertEqual(self.s.row("SELECT uid FROM identity")[0], "4321")

    def test_custom_margin_keeps_pilot_bounds_and_does_not_execute(self):
        preview = self.s.preview("me", SIGNAL, "7.50")
        self.assertEqual(D(preview["margin"]), D("7.50"))
        self.assertLessEqual(D(preview["notional"]), D("7.50"))
        for amount in ["4.99", "20.01", "7.123", "NaN", "Infinity", "1e1", -5, 7.5, True]:
            with self.subTest(amount=amount), self.assertRaises(ValueError):
                self.s.preview("me", SIGNAL, amount)
        self.assertFalse(self.v.writes)

    def test_mismatched_open_time(self):
        self.v.current = [dict(self.v.lead, openTime="1")]
        with self.assertRaises(ValueError):
            self.start()
        self.assertFalse(self.v.writes)

    def test_pagination(self):
        self.start()
        self.s.tick()
        self.v.current = []
        self.v.history = [dict(self.v.lead, subPosId=str(i)) for i in range(300, 200, -1)]
        self.s.tick()
        self.assertEqual(self.s.row("SELECT json_extract(data, '$.history') FROM copies")[0], "201")
        self.v.history = [dict(self.v.lead, closeTime=str(now()))]
        self.s.tick()
        self.assertEqual(len(self.v.writes), 2)

    def test_private_workflow_and_delivery(self):
        def rpc(action, **data):
            return self.s.rpc(dict(chat=1, owner="me", action=action, **data))
        rpc("login", subject="ais")
        rpc("bind", id=rpc("connect")["id"])
        preview = rpc("preview", signal=SIGNAL, margin="20")
        key = preview["id"]
        self.assertNotIn("account", preview)
        self.assertFalse(self.v.writes)
        rpc("approve", id=key, message=3)
        event = rpc("events")
        self.s.tick()
        rpc("ack", id=key, revision=event["revision"])
        self.assertGreater(rpc("events")["revision"], event["revision"])
        self.s.tick()
        self.assertTrue(rpc("history")[0]["protected"])
        rpc("exit", id=key)
        self.s.tick()
        self.s.tick()
        receipt = rpc("history")[0]
        self.assertEqual(receipt["state"], "flat")
        self.assertEqual(D(receipt["exit_price"]), D("2020"))
        self.assertEqual(D(receipt["net"]), D("0.17"))
        rpc("approve", id=key, message=3)
        self.s.tick()
        self.assertEqual(len(self.v.writes), 2)

    def test_cancelled_preview(self):
        p = self.s.preview("me", SIGNAL, 20)
        self.s.rpc(dict(action="login", chat=1, subject="ais"))
        link = self.s.rpc(dict(action="connect", owner="me", chat=1))
        self.s.rpc(dict(action="bind", owner="me", chat=1, id=link["id"]))
        self.s.rpc(dict(action="dismiss", owner="me", chat=1, id=p["id"]))
        with self.assertRaises(ValueError):
            self.s.approve("me", p["id"], 1, 50)
        self.assertFalse(self.v.writes)

    def test_disappears_between_approval_and_submission(self):
        self.start()
        self.v.current = []
        self.s.tick()
        self.assertEqual(self.state()["reason"], "rejected")
        self.assertFalse(self.v.writes)

    def test_cycle(self):
        self.v.lose = True
        key = self.start()
        self.s.approve("me", key, 1, 50)
        self.s.tick()
        self.assertEqual(self.state()["state"], "blocked")
        self.s.db.close()
        self.s = Service(self.path, self.v, LIMITS)
        self.s.tick()
        self.assertTrue(self.state()["protected"])
        self.v.current = []
        self.v.history = [dict(self.v.lead, subPosId="456", closeTime=str(now()))]
        self.s.tick()
        self.assertEqual(self.state()["state"], "close_pending")
        self.v.current = [dict(self.v.lead, subPos="1")]
        self.s.tick()
        self.assertEqual(self.state()["state"], "open")
        self.v.current = []
        self.v.history = [dict(self.v.lead, closeTime=str(now()))]
        self.v.lose = True
        self.s.tick()
        self.s.manual("me", key)
        self.s.tick()
        self.s.tick()
        self.assertEqual(len(self.v.writes), 2)
        self.assertTrue(self.v.writes[-1]["reduceOnly"])
        self.assertEqual(D(self.state()["net"]), D("0.17"))
        self.assertEqual(self.state()["state"], "flat")

    def later(self, ms=MISSING_GRACE_MS):
        return patch("engine.now", side_effect=lambda: now() + ms)

    def copy(self):
        return json.loads(self.s.row("SELECT data FROM copies")[0])

    def test_failed_exit_is_retried(self):
        key = self.start()
        self.s.tick()
        self.s.tick()
        self.v.refuse = True
        self.s.manual("me", key)
        self.s.tick()
        self.s.tick()
        self.assertEqual((self.state()["state"], self.v.refused), ("blocked", 1))
        # An outage longer than the retry limit must not strand the position.
        for step in range(1, 6):
            with self.later(step * MISSING_GRACE_MS):
                self.s.tick()
        self.assertEqual(self.v.refused, 6)
        self.assertTrue(self.v.live)
        self.v.refuse = False
        with self.later(6 * MISSING_GRACE_MS):
            self.s.tick()
        self.assertFalse(self.v.live)
        self.assertTrue(self.v.writes[-1]["reduceOnly"])
        self.s.tick()
        self.assertEqual((self.state()["state"], len(self.v.writes)), ("flat", 2))
        self.assertEqual(D(self.state()["net"]), D("0.17"))

    def test_stop_fires_before_refused_exit(self):
        key = self.start()
        self.s.tick()
        self.s.tick()
        self.v.refuse = True
        self.s.manual("me", key)
        self.s.tick()
        self.v.live = False
        with self.later():
            self.s.tick()
        self.assertEqual((self.state()["state"], len(self.v.writes)), ("flat", 1))
        self.assertEqual(D(self.state()["net"]), D("0.17"))

    def test_unreadable_exit_is_not_retried(self):
        key = self.start()
        self.s.tick()
        self.s.tick()
        self.v.refuse = True
        self.s.manual("me", key)
        self.s.tick()
        with self.later(), patch.object(self.v, "order", side_effect=TimeoutError):
            self.s.tick()
        self.assertEqual((self.state()["state"], self.v.refused), ("blocked", 1))

    def test_rejected_entry_frees_slot(self):
        self.start()
        self.v.refuse = True
        self.s.tick()
        self.s.tick()
        self.assertEqual(self.state()["state"], "blocked")
        with self.later():
            self.s.tick()
        copy = self.copy()
        self.assertEqual((copy["state"], copy["reason"], copy["net"]), ("flat", "rejected", "0"))
        self.assertNotIn("error", copy)
        self.assertFalse(self.s.row("SELECT 1 FROM copies WHERE active=1"))
        self.assertEqual(self.v.refused, 1)

    def test_missing_entry_with_other_evidence_keeps_slot(self):
        self.start()
        self.v.refuse = True
        self.s.tick()
        for method in ("positions", "stops"):
            with self.later(), patch.object(self.v, method, return_value=[{}]):
                self.s.tick()
            self.assertEqual(self.state()["state"], "blocked")
        with self.later(), patch.object(self.s, "trades", return_value=[{}]):
            self.s.tick()
        self.assertEqual(self.state()["state"], "blocked")

    def test_pause_after_fill(self):
        key = self.start()
        self.s.tick()
        self.s.manual("me", key)
        self.s.tick(paused=True)
        self.assertEqual(len(self.v.writes), 2)

    def test_unreadable_stop(self):
        self.start()
        self.s.tick()
        with patch.object(self.v, "stops", side_effect=TimeoutError):
            self.s.tick()
        self.assertEqual(self.state()["reason"], "protection_unverified")
        self.assertTrue(self.v.writes[-1]["reduceOnly"])

    def test_missing_stop(self):
        self.start()
        self.v.protection = False
        self.s.tick()
        self.s.tick()
        self.assertTrue(self.v.writes[-1].get("reduceOnly"))

    def test_expiry_ownership_slot(self):
        p = self.s.preview("me", SIGNAL, 20)
        with self.assertRaises(ValueError):
            self.s.approve("other", p["id"], 1, 50)
        with patch("engine.now", return_value=p["expires"]):
            with self.assertRaises(ValueError):
                self.s.approve("me", p["id"], 1, 50)
        self.start()
        with self.assertRaises(ValueError):
            self.s.approve("me", p["id"], 1, 50)
        self.s.tick(paused=True)
        self.assertFalse(self.v.writes)

    def test_demo_headers(self):
        v = Venue(dict(self.v.env, DEMO_KEY="key", DEMO_SECRET="secret", DEMO_PASSPHRASE="pass"))
        with patch("venue.call", return_value={"code": "0", "data": []}) as http:
            v.api("account/config")
            self.assertEqual(http.call_args.args[-1]["x-simulated-trading"], "1")
            v.api("market/ticker", private=False)
            self.assertNotIn("OK-ACCESS-KEY", http.call_args.args[-1])

    def test_ledger_refuses_another_chat_account_or_instrument(self):
        folder = self.path.rsplit("/", 1)[0]
        self.s = Service(folder + "/ledger.sqlite", self.v, LIMITS)  # The file run() opens.
        self.start()  # A queued copy and a signed-in identity belong to chat 1.
        env = dict(DEMO_DIR=folder, DEMO_SOCKET=folder + "/worker.sock", DEMO_CHAT="1", DEMO_UID="10000",
                   DEMO_SYMBOL=SIGNAL["instrument"], DEMO_KEY="k", DEMO_SECRET="s", DEMO_PASSPHRASE="p",
                   **{"DEMO_" + name.upper(): str(value) for name, value in LIMITS.items()})
        bind_pilot(self.s, "1", "10000", SIGNAL["instrument"])
        pilot = Path(folder + "/worker.sock.chat")
        for change in (dict(DEMO_CHAT="2"), dict(DEMO_UID="20000"), dict(DEMO_SYMBOL="BTC-USDT-SWAP")):
            pilot.write_text("1")
            with patch.dict(os.environ, {**env, **change}, clear=True), \
                    patch.object(Venue, "account", lambda venue: venue.env["DEMO_UID"]), \
                    patch("socketserver.UnixStreamServer", side_effect=AssertionError("worker started")):
                with self.assertRaises(ValueError):
                    run()
            self.assertFalse(pilot.exists(), change)
            self.assertFalse(Path(env["DEMO_SOCKET"]).exists(), change)
        self.assertEqual(tuple(self.s.row("SELECT chat,uid FROM pilot")), ("1", "10000"))

    def test_order_expiry_and_missing(self):
        v = Venue(dict(self.v.env, DEMO_KEY="key", DEMO_SECRET="secret", DEMO_PASSPHRASE="pass"))
        accepted = {"code": "0", "data": [dict(sCode="0", ordId="1")]}
        with patch("venue.call", return_value=accepted) as http:
            v.exit(dict(side="long"), D(1), "client")
            self.assertLessEqual(int(http.call_args.args[-1]["expTime"]), now() + 5000)
        with patch("venue.call", return_value={"code": "51603", "data": []}):
            with self.assertRaises(Missing):
                v.order("client")
        with patch("venue.call", return_value={"code": "50001", "data": []}):
            with self.assertRaises(ValueError) as failure:
                v.order("client")
            self.assertNotIsInstance(failure.exception, Missing)


if __name__ == "__main__":
    unittest.main()
