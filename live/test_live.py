# © 2026–2027 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT

import json
import tempfile
import time
import unittest
from decimal import Decimal as D
from unittest.mock import patch

from worker import Pilot, PAIR, Rejected, STEPS, Unknown, api


class LiveTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = folder.name + "/pilot.db"
        self.config = dict(uid="12", acctLv="1", perm="read_only,trade", enableSpotBorrow=False)
        self.writes = []
        self.result = {}
        self.deposits = []
        self.btc, self.usdt, self.settle = "0.001", "15", False
        self.restart()

    def restart(self):
        self.pilot = Pilot(self.path, "12", "34", "25", self.exchange)
        self.addCleanup(self.pilot.db.close)

    def exchange(self, route, params=None, write=False, public=False):
        if write:
            self.writes.append((route, params))
            if self.settle:
                self.fill(params)
            raise TimeoutError
        if self.result is None and route in ("trade/order", "asset/transfer-state"):
            raise Unknown("51603" if route == "trade/order" else "empty")
        return {
            "account/config": [self.config],
            "account/balance": [dict(details=[dict(ccy="USDT", availBal=self.usdt), dict(ccy="BTC", availBal=self.btc)])],
            "asset/balances": [dict(ccy="USDT", availBal="20")],
            "public/instruments": [dict(instId=PAIR, state="live", lotSz="0.00001", tickSz="0.1", minSz="0.0001")],
            "market/books": [dict(asks=[["50000"]], bids=[["49000"]], ts=int(time.time()*1000))],
            "asset/deposit-history": self.deposits,
            "asset/transfer-state": [self.result],
            "trade/order": [self.result]
        }[route]

    def fill(self, req):
        """The venue takes at most 0.0006 BTC of a sale at once."""
        if "clientId" in req:
            self.usdt = "0.004"
            self.result = dict(req, state="success")
            return
        size = min(D(req["sz"]), D("0.0006"))
        self.btc, self.usdt = str(D(self.btc)-size), str(D(self.usdt)+size*D(req["px"]))
        self.result = dict(req, state="filled" if size == D(req["sz"]) else "canceled", accFillSz=str(size),
                           avgPx=req["px"], fee="0", feeCcy="USDT")

    def stop(self):
        self.pilot.next_quote = 0
        q = self.call("stop")
        self.call("confirm", id=q["id"], code=q["code"])
        return q

    def messages(self, polls):
        seen = []
        for _ in range(polls):
            event = self.call("poll")
            if event:
                seen.append(event["message"])
                self.call("ack", id=event["id"])
        return seen

    def call(self, action, **args):
        if action == "poll":
            args.setdefault("authorized", True)
        return self.pilot.run("34", action, **args)

    def submit(self, action):
        q = self.call(action, amount="10")
        self.assertFalse(self.writes)
        args = dict(id=q["id"], code=q["code"])
        self.call("confirm", **args)
        with self.assertRaises(ValueError):
            self.call("confirm", **args)
        return self.writes[0][1]

    def test_unknown_never_resubmits_even_after_restart(self):
        request = self.submit("buy")
        self.assertEqual(("cash", "ioc", "0.0002"), (request["tdMode"], request["ordType"], request["sz"]))
        self.restart()
        self.call("poll")
        with self.assertRaises(ValueError):
            self.call("buy", amount="10")
        self.result = dict(request, state="canceled", accFillSz="0.0001", avgPx="49998", fee="-0.0000001", feeCcy="BTC")
        self.call("poll")
        wallet = self.call("wallet")
        self.assertIn("0.0001 BTC @ 49998 USDT", wallet["last"][1])
        self.assertEqual("15", wallet["remaining"])
        self.assertEqual(1, len(self.writes))

    def test_definite_rejection_is_terminal(self):
        q = self.call("buy", amount="10")
        def reject(*args, **kwargs):
            if kwargs.get("write"):
                raise Rejected("51008")
            return self.exchange(*args, **kwargs)
        self.pilot.api = reject
        result = self.call("confirm", id=q["id"], code=q["code"])
        self.assertIn("51008", result["result"])
        self.assertIsNone(self.pilot.pending())
        self.assertIn("51008", self.call("poll")["message"])

    def test_timeout_and_missing_history_never_release_or_repeat(self):
        for action in ("fund", "buy"):
            with self.subTest(action=action):
                self.path += action
                self.restart()
                self.writes.clear()
                self.submit(action)
                self.stop()
                self.restart()
                self.result = None
                with patch("worker.time.time", return_value=time.time()+90):
                    self.call("poll")
                self.assertTrue(self.pilot.pending())
                self.assertEqual(1, len(self.writes))

    def release(self, later):
        self.pilot.next_quote = 0
        with patch("worker.time.time", return_value=later):
            quote = self.call("release", id=(self.pilot.pending() or ["missing"])[0])
            return quote, self.call("confirm", id=quote["id"], code=quote["code"])

    def test_owner_releases_only_what_okx_does_not_know(self):
        now = time.time()
        with self.assertRaises(ValueError):
            self.release(now)
        self.pilot.next_quote = 0
        request = self.submit("buy")
        self.result = None
        with self.assertRaises(ValueError):
            self.release(now+30)
        self.result = None
        exchange = self.pilot.api
        def busy(route, *args, **kwargs):
            if route == "trade/order":
                raise TimeoutError
            return exchange(route, *args, **kwargs)
        self.pilot.api = busy
        with self.assertRaises(TimeoutError):
            self.release(now+90)
        self.pilot.api = exchange
        self.assertTrue(self.pilot.pending())
        quote, done = self.release(now+90)
        self.assertEqual(request["clOrdId"], quote["id"])
        self.assertIn("ордер не знайдено (51603)", quote["summary"])
        self.assertIn("закрито вручну", done["result"])
        self.assertIsNone(self.pilot.pending())
        self.assertIn("закрито вручну", self.messages(1)[0])
        self.assertEqual("15", self.call("wallet")["remaining"])
        self.assertEqual(1, len(self.writes))

    def test_known_request_cannot_be_released_after_history_disappears(self):
        now = time.time()
        request = self.submit("buy")
        known = [dict(request, state="live"), dict(request, state="filled", accFillSz=request["sz"], avgPx="1", fee="0", feeCcy="BTC")]
        for self.result in known:
            with self.assertRaises(ValueError):
                self.release(now+90)
        self.restart()
        self.result = None
        with self.assertRaises(ValueError):
            self.release(now+90)
        self.assertTrue(self.pilot.pending())

    def test_accepted_transfer_survives_restart_and_empty_lookup(self):
        original = self.exchange
        def accept(route, params=None, write=False, **kwargs):
            if write:
                return [dict(transId="123", clientId=params["clientId"])]
            return original(route, params, **kwargs)
        self.pilot.api = accept
        q = self.call("fund", amount="10")
        self.call("confirm", id=q["id"], code=q["code"])
        self.restart()
        self.result = None
        with self.assertRaises(ValueError):
            self.release(time.time()+90)
        self.assertTrue(self.pilot.pending())

    @patch.dict("os.environ", LIVE_KEY="key", LIVE_PASSPHRASE="phrase", LIVE_SECRET="secret")
    @patch("worker.http.client.HTTPSConnection")
    def test_processing_transfer_blocks_release_and_stop_retry_after_restart(self, connection):
        response = connection.return_value.getresponse.return_value
        response.status = 200
        response.read.return_value = b'{"code":"58124","data":[],"msg":"Transfer processing, transfer id:123"}'

        def exchange(route, params=None, write=False, **kwargs):
            if write:
                self.writes.append((route, params))
                return api(route, params, write=True)
            return self.exchange(route, params, **kwargs)

        self.btc = "0"
        self.pilot.api = exchange
        self.stop()
        self.call("poll")
        (route, request), = self.writes
        self.assertEqual("asset/transfer", route)
        self.restart()
        self.result = None
        self.call("poll")
        with self.assertRaises(ValueError):
            self.release(time.time()+90)
        self.call("poll")
        self.assertEqual(request["clientId"], self.pilot.pending()[0])
        self.assertEqual(1, len(self.writes))
        self.fill(request)
        self.call("poll")
        self.assertIsNone(self.pilot.pending())
        self.assertIsNone(self.pilot.stopping())

    def test_pre_upgrade_pending_request_requires_reconciliation(self):
        request = self.submit("buy")
        self.pilot.db.execute("DROP TABLE release_candidates")
        self.pilot.db.commit()
        self.restart()
        self.result = None
        with self.assertRaises(ValueError):
            self.release(time.time()+90)
        self.result = dict(request, state="canceled", accFillSz="0")
        self.call("poll")
        self.assertIsNone(self.pilot.pending())

    def test_stale_wallet_or_expired_history_cannot_release(self):
        self.submit("buy")
        self.result = None
        self.pilot.next_quote = 0
        with patch("worker.time.time", return_value=time.time()+90), self.assertRaises(ValueError):
            self.call("release", id="stale")
        with self.assertRaises(ValueError):
            self.release(time.time()+7*86400)
        self.assertTrue(self.pilot.pending())

    def test_poll_between_preview_and_code_preserves_evidence(self):
        request = self.submit("buy")
        self.result = None
        self.pilot.next_quote = 0
        with patch("worker.time.time", return_value=time.time()+90):
            quote = self.call("release", id=request["clOrdId"])
            self.result = dict(request, state="live")
            self.call("poll")
            self.result = None
            with self.assertRaises(ValueError):
                self.call("confirm", id=quote["id"], code=quote["code"])
        self.assertTrue(self.pilot.pending())

    def test_a_late_answer_beats_a_release(self):
        request = self.submit("buy")
        self.result = None
        self.pilot.next_quote = 0
        with patch("worker.time.time", return_value=time.time()+90):
            quote = self.call("release", id=(self.pilot.pending() or ["missing"])[0])
            self.result = dict(request, state="live")
            with self.assertRaises(ValueError):
                self.call("confirm", id=quote["id"], code=quote["code"])
        self.assertTrue(self.pilot.pending())

    def test_release_lets_a_waiting_stop_go_on(self):
        self.submit("fund")
        self.stop()
        self.result = None
        self.call("poll")
        self.assertEqual(1, len(self.writes))
        quote, _ = self.release(time.time()+90)
        self.assertIn("Стоп продовжиться автоматично", quote["summary"])
        self.assertTrue(self.pilot.stopping())
        self.call("poll")
        self.assertEqual("sell", self.writes[-1][1]["side"])

    def test_stop_expires_while_pending_without_unlocking_the_write(self):
        self.submit("buy")
        self.stop()
        with patch("worker.time.time", return_value=time.time()+3601):
            self.call("poll")
        self.assertIsNone(self.pilot.stopping())
        self.assertTrue(self.pilot.pending())
        self.assertEqual(1, len(self.writes))

    def test_revocation_cancels_stop_and_still_reconciles(self):
        req = self.submit("buy")
        self.stop()
        self.result = dict(req, state="canceled", accFillSz="0")
        self.call("poll", authorized=False)
        self.call("poll")
        self.assertIsNone(self.pilot.pending())
        self.assertIsNone(self.pilot.stopping())
        self.assertEqual(1, len(self.writes))

    def test_slow_market_lookup_cannot_extend_authority(self):
        self.stop()
        now = time.time()
        with patch("worker.time.time", return_value=now) as clock:
            def slow_market(side):
                clock.return_value = now + 3601
                return D(49000), D("0.00001"), D("0.0001")

            with patch.object(self.pilot, "market", slow_market):
                self.pilot.advance()
        self.assertFalse(self.writes)
        self.assertIsNone(self.pilot.stopping())

    def test_stop_sells_everything_and_returns_usdt_beyond_the_cap(self):
        self.pilot.db.execute("INSERT INTO orders VALUES('old',?,'25','{}','done')", (time.time(),))
        self.pilot.db.commit()
        self.settle = True
        self.stop()
        self.assertFalse(self.writes)
        self.assertTrue(self.call("wallet")["stopping"])
        for action in ("buy", "sell", "fund", "stop"):
            self.pilot.next_quote = 0
            with self.assertRaises(ValueError):
                self.call(action, **({} if action == "stop" else {"amount": "1"}))
        seen = self.messages(3)
        self.restart()
        seen += self.messages(9)
        sells, transfer = [w[1] for w in self.writes[:2]], self.writes[2][1]
        self.assertEqual([("sell", "0.001"), ("sell", "0.0004")], [(w["side"], w["sz"]) for w in sells])
        self.assertEqual(("18", "6", "64.00"), (transfer["from"], transfer["to"], transfer["amt"]))
        self.assertEqual(3, len(self.writes))
        self.assertIn("СТОП завершено", seen[-1])
        self.assertFalse(self.call("wallet")["stopping"])
        self.assertEqual("0", self.call("wallet")["remaining"])

    def test_stop_waits_for_an_unresolved_order(self):
        request = self.submit("buy")
        self.stop()
        self.messages(3)
        self.assertEqual(1, len(self.writes))
        self.result = dict(request, state="canceled", accFillSz="0")
        self.call("poll")
        self.assertEqual(["buy", "sell"], [w[1]["side"] for w in self.writes])

    def test_stop_gives_up_and_says_what_is_left(self):
        self.stop()
        for _ in range(STEPS+5):
            self.call("poll")
            if self.pilot.pending():
                self.result = dict(self.writes[-1][1], state="canceled", accFillSz="0")
        self.assertEqual(STEPS, len(self.writes))
        self.assertIsNone(self.pilot.stopping())
        self.assertIn("не завершено · у Trading лишилось 0.001 BTC", self.messages(60)[-1])

    def test_stop_returns_usdt_and_leaves_dust(self):
        self.btc, self.settle = "0.00005", True
        self.stop()
        seen = self.messages(6)
        self.assertEqual(["asset/transfer"], [w[0] for w in self.writes])
        self.assertIn("0.00005 BTC, менше за мінімум", seen[-1])

    @patch.dict("os.environ", LIVE_KEY="key", LIVE_PASSPHRASE="phrase", LIVE_SECRET="secret")
    @patch("worker.http.client.HTTPSConnection")
    def test_only_original_validated_refusals_release_the_lock(self, connection):
        order = dict(clOrdId="a", ordId="", sCode="51020")
        for route, write, reply, error in [
                ("trade/order", True, dict(code="1", data=[order]), Rejected),
                ("trade/order", True, dict(code="1", data=[dict(order, sCode="51008")]), Rejected),
                ("asset/transfer", True, dict(code="58116", data=[]), Rejected),
                ("trade/order", True, dict(code="1", data=[dict(order, sCode="51131")]), Rejected),
                ("trade/order", True, dict(code="1", data=[dict(order, sCode="51149")]), ValueError),
                ("trade/order", True, dict(code="50037", data=[]), Rejected),
                ("trade/order", True, dict(code="50110", data=[], status=401), Rejected),
                ("asset/transfer", True, dict(code="50011", data=[], status=429), Rejected),
                ("trade/order", True, dict(code="50004", data=[], status=400), ValueError),
                ("asset/transfer", True, dict(code="50013", data=[], status=429), ValueError),
                ("asset/transfer-state", False, dict(code="58124", data=[]), ValueError),
                ("trade/order", False, dict(code="50110", data=[], status=401), ValueError),
                ("trade/order", False, dict(code="51603", data=[]), Unknown),
                ("asset/transfer-state", False, dict(code="0", data=[]), Unknown),
                ("trade/order", True, dict(code="1", data=[dict(order, clOrdId="b")]), ValueError),
                ("trade/order", True, dict(code="1", data=[dict(order, sCode="51016")]), ValueError),
                ("asset/transfer-state", False, dict(code="58116", data=[]), ValueError),
                ("asset/transfer-state", False, dict(code="58129", data=[]), ValueError),
                ("asset/transfer-state", False, dict(code="58103", data=[]), ValueError),
                ("asset/transfer-state", False, dict(code="0", data=None), ValueError),
                ("trade/order", False, dict(code="51603", data=[order]), ValueError),
                ("trade/order", True, dict(code="50037"), ValueError),
                ("asset/transfer", True, dict(code="58116", data={}), ValueError),
                ("asset/transfer-state", False, dict(code="58102", data=[]), ValueError),
                ("trade/order", False, dict(code="50013", data=[]), ValueError)]:
            response = connection.return_value.getresponse.return_value
            response.status, response.read.return_value = reply.get("status", 200), json.dumps(reply).encode()
            with self.subTest(route=route, reply=reply), self.assertRaises(error) as raised:
                api(route, {"clOrdId": "a"}, write=write)
            self.assertIs(error, type(raised.exception))

    def test_sale_requires_matching_evidence(self):
        req = self.submit("sell")
        self.result = dict(req, state="filled", accFillSz=req["sz"], avgPx="49000", fee="-0.01", feeCcy="USDT")
        self.result["clOrdId"] = "another"
        self.call("poll")
        self.assertTrue(self.pilot.pending())
        self.result.update(req)
        self.call("poll")
        self.assertIsNone(self.pilot.pending())

    def test_funding_only_to_own_trading_balance(self):
        req = self.submit("fund")
        self.assertEqual(("6", "18", "10"), (req["from"], req["to"], req["amt"]))
        self.result = dict(req, state="success")
        self.call("poll")
        self.assertIn("success", self.call("wallet")["last"][1])

    def test_only_new_confirmed_deposits_once(self):
        row = dict(ccy="USDT", state="1", depId="33", ts=self.pilot.started, amt="10")
        self.deposits = [row, dict(row, state="2", ts=1, depId="old")]
        self.assertEqual({}, self.call("poll"))
        row["state"] = "2"
        event = self.call("poll")
        self.assertIn("+10 USDT", event["message"])
        self.call("ack", id=event["id"])
        self.assertEqual({}, self.call("poll"))

    def test_refuse_wrong_owner_borrow_or_withdrawal(self):
        with self.assertRaises(ValueError):
            self.pilot.run("55", "wallet")
        for bad in [dict(uid="13"), dict(perm="read_only,trade,withdraw"), dict(enableSpotBorrow=True), dict(acctLv="2")]:
            with patch.dict(self.config, bad), self.assertRaises(ValueError):
                self.call("wallet")

    def test_bad_amounts_and_minimum(self):
        for action, amount in [("buy", "1"), ("buy", "16"), ("fund", "21"), ("sell", "26"),
                               ("buy", "NaN"), ("fund", "-1"), ("sell", "1e1"), ("buy", "5.001")]:
            self.pilot.next_quote = 0
            with self.assertRaises(ValueError):
                self.call(action, amount=amount)
        self.assertFalse(self.writes)

    def test_code_one_attempt_and_expiry(self):
        q = self.call("buy", amount="10")
        for code in ("bad", q["code"]):
            with self.assertRaises(ValueError):
                self.call("confirm", id=q["id"], code=code)
        self.pilot.next_quote = 0
        q = self.call("buy", amount="10")
        with patch("worker.time.monotonic", return_value=time.monotonic()+61), self.assertRaises(ValueError):
            self.call("confirm", id=q["id"], code=q["code"])
        self.assertFalse(self.writes)

    @patch.dict("os.environ", LIVE_KEY="key", LIVE_PASSPHRASE="phrase", LIVE_SECRET="secret")
    @patch("worker.http.client.HTTPSConnection")
    def test_post_no_redirect_or_retry(self, connection):
        client = connection.return_value
        client.getresponse.return_value.status = 307
        with self.assertRaises(ValueError):
            api("trade/order", {"side": "buy"}, write=True)
        client.request.assert_called_once()
        method, path, _, headers = client.request.call_args.args
        self.assertEqual(("POST", "/api/v5/trade/order"), (method, path))
        self.assertIn("expTime", headers)
        self.assertNotIn("x-simulated-trading", headers)
