# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT

import tempfile
import time
import unittest
from unittest.mock import patch

from worker import Pilot, PAIR, Rejected, api


class LiveTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = folder.name + "/pilot.db"
        self.config = dict(uid="12", acctLv="1", perm="read_only,trade", enableSpotBorrow=False)
        self.writes = []
        self.result = {}
        self.deposits = []
        self.restart()

    def restart(self):
        self.pilot = Pilot(self.path, "12", "34", "25", self.exchange)
        self.addCleanup(self.pilot.db.close)

    def exchange(self, route, params=None, write=False, public=False):
        if write:
            self.writes.append((route, params))
            raise TimeoutError
        return {
            "account/config": [self.config],
            "account/balance": [dict(details=[dict(ccy="USDT", availBal="15"), dict(ccy="BTC", availBal="0.001")])],
            "asset/balances": [dict(ccy="USDT", availBal="20")],
            "public/instruments": [dict(instId=PAIR, state="live", lotSz="0.00001", tickSz="0.1", minSz="0.0001")],
            "market/books": [dict(asks=[["50000"]], bids=[["49000"]], ts=int(time.time()*1000))],
            "asset/deposit-history": self.deposits,
            "asset/transfer-state": [self.result],
            "trade/order": [self.result]
        }[route]

    def call(self, action, **args):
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
