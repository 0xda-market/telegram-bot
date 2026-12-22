# © 2026 aiaiaiai · aiaiaiai.org
"""Check the socket and reconciliation heartbeat without requesting trading data."""
import json
import os
import socket


def ready():
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(3)
        client.connect(os.environ["DEMO_SOCKET"])
        client.sendall(b'{"action":"health"}\n')
        with client.makefile("rb") as reply:
            return json.loads(reply.readline(256)) == {"data": {"ready": True}}


if __name__ == "__main__":
    try:
        raise SystemExit(0 if ready() else 1)
    except (OSError, ValueError):
        raise SystemExit(1)
