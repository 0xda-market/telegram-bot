# © 2026 aiaiaiai · aiaiaiai.org
"""Local-only, single-account demo executor. Run separately from Rack."""
import fcntl
import json
import os
import re
import socketserver
import threading
import time
from pathlib import Path
from urllib.parse import urlencode, urlsplit
from engine import Engine, policy, token
from venue import Venue, call, now, one, require

PUBLIC = """id state mode side symbol trader lead_price opened observed price ts margin
notional size stop loss costs expires free remaining filled average protected reason
gross fees funding exit_price net error approved submitted detected finished missing_since lead_size""".split()


def public(p):
    return {k: p[k] for k in PUBLIC if k in p}


class Service(Engine):
    def __init__(self, path, venue, limits):
        super().__init__(path, venue, limits)
        self.heartbeat = None
        self.env = venue.env
        self.db.executescript("""
          CREATE TABLE IF NOT EXISTS identity(
            chat TEXT PRIMARY KEY, subject TEXT UNIQUE, owner TEXT UNIQUE, account TEXT UNIQUE,
            uid TEXT UNIQUE, signed INTEGER);
          CREATE TABLE IF NOT EXISTS oauth(
            state TEXT PRIMARY KEY, subject TEXT, expires INTEGER, uid TEXT);
        """)

    def rpc(self, req):
        op = req["action"]
        if op == "health":
            return {"ready": self.heartbeat is not None and time.monotonic() - self.heartbeat < 90}
        if op == "callback":
            return self.callback(req)
        chat = self.env["DEMO_CHAT"]
        if op == "login":
            require(str(req["chat"]) == chat and req["subject"], "identity")
            with self.db:
                changed = self.db.execute("""INSERT INTO identity(chat,subject,signed) VALUES(?,?,?)
                    ON CONFLICT(chat) DO UPDATE SET signed=excluded.signed
                    WHERE identity.subject=excluded.subject""", (chat, req["subject"], now()))
                require(changed.rowcount, "identity")
            return {}
        actor = self.row("SELECT * FROM identity WHERE chat=?", chat)
        if op == "events" and not actor:
            return {}
        require(actor, "login")
        owner = req.get("owner")
        if op == "history":
            require(owner and actor["owner"] == owner, "identity")
            return [public(json.loads(r[0])) for r in self.db.execute(
                "SELECT data FROM copies WHERE owner=? ORDER BY rowid DESC LIMIT 20", (owner,))]
        require(str(req["chat"]) == chat, "identity")
        if op == "events":
            row = self.row("SELECT * FROM copies WHERE delivered<revision ORDER BY active DESC, rowid DESC LIMIT 1")
            if not row:
                return {}
            p = json.loads(row["data"])
            return dict(public(p), message=p["message"], revision=row["revision"])
        if op == "ack":
            with self.db:
                self.db.execute("UPDATE copies SET delivered=max(delivered,?) WHERE id=? AND revision>=?",
                                (req["revision"], req["id"], req["revision"]))
            return {}
        require(owner and actor["owner"] in (None, owner), "identity")
        if op in ("connect", "bind"):
            require(now() - actor["signed"] < 600000, "login")
            account = self.v.account()
            if op == "connect":
                return self.connect(actor, account)
            with self.db:
                row = self.row("DELETE FROM oauth WHERE state=? AND subject=? AND expires>? RETURNING uid",
                               req["id"], actor["subject"], now())
                require(row and row["uid"] == self.env.get("OKX_UID", account), "identity")
                require(self.db.execute("""UPDATE identity SET owner=?,uid=?,account=?
                    WHERE subject=? AND (owner IS NULL OR (owner=? AND uid=? AND account=?))""",
                    (owner, row["uid"], account, actor["subject"], owner, row["uid"], account)).rowcount, "identity")
            return {}
        require(actor["account"] == self.env["DEMO_UID"] and actor["owner"] == owner, "connect")
        require(actor["uid"] == self.env.get("OKX_UID", actor["account"]), "identity")
        if op == "preview":
            return public(self.preview(owner, req["signal"], req["margin"]))
        key = req["id"]
        if op == "approve":
            return public(self.approve(owner, key, chat, req["message"]))
        if op == "exit":
            self.manual(owner, key)
        elif op == "dismiss":
            with self.db:
                self.db.execute("DELETE FROM previews WHERE owner=? AND id=?", (owner, key))
        else:
            raise ValueError("unsupported")
        return {}

    def connect(self, actor, account):
        # Explicit, operator-provisioned demo pairing or approved read-only OAuth.
        oauth = "OKX_UID" in self.env
        with self.db:
            row = self.row("SELECT * FROM oauth WHERE subject=? AND expires>? AND uid IS NOT NULL",
                           actor["subject"], now())
            if row:
                return dict(id=row["state"], suffix=row["uid"][-4:])
            state = token()
            self.db.execute("DELETE FROM oauth")
            self.db.execute("INSERT INTO oauth VALUES(?,?,?,?)",
                            (state, actor["subject"], now() + 300000, None if oauth else account))
        if not oauth:
            return dict(id=state, suffix=account[-4:])
        return dict(url=self.endpoint("AUTH") + "?" + urlencode(dict(
            response_type="code", client_id=self.env["OKX_CLIENT_ID"], state=state,
            redirect_uri=self.env["OKX_REDIRECT"], scope=self.env["OKX_READ_SCOPE"])))

    def endpoint(self, name):
        path = self.env["OKX_" + name + "_PATH"]
        require(re.fullmatch("/[a-zA-Z0-9/_-]+", path))
        return "https://www.okx.com" + path

    def callback(self, req):
        with self.db:
            row = self.row("""DELETE FROM oauth WHERE state=? AND expires>? AND uid IS NULL
                              RETURNING subject,expires""", req["state"], now())
            require(row and req["code"], "expired")
        data = urlencode(dict(grant_type="authorization_code", code=req["code"],
                              redirect_uri=self.env["OKX_REDIRECT"], client_id=self.env["OKX_CLIENT_ID"],
                              client_secret=self.env["OKX_CLIENT_SECRET"]))
        response = call("www.okx.com", "POST", urlsplit(self.endpoint("TOKEN")).path, data,
                        {"Content-Type": "application/x-www-form-urlencoded"})
        access = response["access_token"]
        require(access and response["scope"] == self.env["OKX_READ_SCOPE"])
        profile = call("www.okx.com", "GET", "/api/v5/account/config", "",
                       {"Authorization": "Bearer " + access})
        require(profile["code"] == "0")
        uid = one(profile["data"])["uid"]
        require(uid and uid == self.env["OKX_UID"], "identity")
        with self.db:
            self.db.execute("INSERT INTO oauth VALUES(?,?,?,?)", (token(), row["subject"], row["expires"], uid))
        return {}


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(4)
        line = self.rfile.readline(16384)
        if not line:
            return  # The bot only checked that the worker is listening.
        try:
            request = json.loads(line)
            reply = {"data": self.server.service.rpc(request)}
        except Exception as exc:
            safe = {"expired", "login", "connect", "identity", "instrument", "risk",
                    "minimum", "busy", "missing", "stale", "drift", "account", "leverage"}
            reply = {"error": str(exc) if str(exc) in safe else "unavailable"}
        self.wfile.write((json.dumps(reply) + "\n").encode())


def bind_pilot(service, chat, uid, symbol):
    """Pin the ledger to its first chat, account and instrument, and refuse any other."""
    # A different chat must never inherit previously queued Telegram deliveries.
    with service.db:
        service.db.execute("CREATE TABLE IF NOT EXISTS pilot (id INTEGER PRIMARY KEY, chat TEXT, uid TEXT, symbol TEXT)")
        binding = (chat, uid, symbol)
        service.db.execute("INSERT OR IGNORE INTO pilot VALUES(1,?,?,?)", binding)
        require(tuple(service.row("SELECT chat,uid,symbol FROM pilot WHERE id=1")) == binding)
        require(not service.row("SELECT 1 FROM identity WHERE chat<>? OR account<>?", chat, uid))
        require(not service.row("SELECT 1 FROM copies WHERE CAST(json_extract(data,'$.chat') AS TEXT)<>? "
                                "OR json_extract(data,'$.account')<>? OR json_extract(data,'$.symbol')<>?", *binding))


def run():
    os.umask(0o077)
    root = Path(os.environ["DEMO_DIR"])
    root.mkdir(exist_ok=True)
    lock = (root / "lock").open("a")
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    db = root / "ledger.sqlite"
    sock = Path(os.environ["DEMO_SOCKET"])
    pilot = sock.with_name(sock.name + ".chat")
    pilot.unlink(missing_ok=True)
    sock.unlink(missing_ok=True)
    require(re.fullmatch(r"[1-9][0-9]{0,17}", os.environ["DEMO_CHAT"]))
    limits = policy(os.environ)
    venue = Venue(os.environ)
    require(all(os.environ[k] for k in ("DEMO_UID", "DEMO_KEY", "DEMO_SECRET", "DEMO_PASSPHRASE", "DEMO_CHAT")))
    if any(k.startswith("OKX_") for k in os.environ):
        require(all(os.environ[k] for k in ("OKX_UID", "OKX_CLIENT_ID", "OKX_CLIENT_SECRET", "OKX_REDIRECT",
                                            "OKX_AUTH_PATH", "OKX_TOKEN_PATH", "OKX_READ_SCOPE")))
        require(os.environ["OKX_REDIRECT"].startswith("https://"))
    venue.account()
    service = Service(db, venue, limits)
    bind_pilot(service, os.environ["DEMO_CHAT"], os.environ["DEMO_UID"], venue.inst)

    def monitor():
        engine = Engine(db, venue, limits)
        while True:
            try:
                engine.tick((root / "pause").exists())
                service.heartbeat = time.monotonic()
            except Exception as error:
                print("reconciliation failed", type(error).__name__, flush=True)
            time.sleep(2)

    with socketserver.UnixStreamServer(str(sock), Handler) as server:
        server.service = service
        threading.Thread(target=monitor, daemon=True).start()
        temporary = pilot.with_suffix(".tmp")
        temporary.write_text(os.environ["DEMO_CHAT"], encoding="ascii")
        temporary.replace(pilot)
        server.serve_forever()


if __name__ == "__main__":
    run()
