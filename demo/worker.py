# © 2026 aiaiaiai · aiaiaiai.org
"""Initialize Docker volumes, then permanently drop privileges before network I/O."""
import os
from pathlib import Path

from service import run
from venue import require


def main():
    paths = (Path("/var/lib/okx-demo"), Path("/run/okx-demo"))
    require(os.environ["DEMO_DIR"] == str(paths[0]))
    require(os.environ["DEMO_SOCKET"] == str(paths[1] / "worker.sock"))
    mounts = {line.split()[4] for line in Path("/proc/self/mountinfo").read_text().splitlines()}
    for path in paths:
        require(str(path) in mounts and path.is_dir() and not path.is_symlink())
        os.chown(path, 10001, 10001)
        path.chmod(0o700)
    os.setgroups([])
    os.setgid(10001)
    os.setuid(10001)
    run()


if __name__ == "__main__":
    main()
