# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT
"""Healthy while the worker answers on its socket. The empty request reaches no action and no exchange."""
import json
import socket


def ready(path="/run/live/worker.sock"):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(25)
        client.connect(path)
        client.sendall(b"{}\n")
        with client.makefile("rb") as reply:
            return json.loads(reply.readline(256)) == {"error": "unavailable"}


if __name__ == "__main__":
    try:
        raise SystemExit(0 if ready() else 1)
    except (OSError, ValueError):
        raise SystemExit(1)
