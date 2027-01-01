"""Expose the optional dedicated identity only while checking or signing."""
import fcntl
import os
from pathlib import Path
import re
import shlex
import signal
import subprocess
import sys


def security(*args):
    return subprocess.check_output(["/usr/bin/security", *args], text=True)


def keychains():
    return shlex.split(security("list-keychains", "-d", "user"))


def unlock(chain):
    # Interactive security reads from a pipe, keeping the password out of argv and logs.
    password = sys.stdin.buffer.readline(68).rstrip(b"\r\n")
    if not re.fullmatch(rb"[0-9A-F]{64}", password):
        sys.exit("Missing dedicated keychain password. Run ios/mac.ps1 on the signing PC.")
    command = b'unlock-keychain -p ' + password + b' "' + bytes(chain) + b'"\n'
    subprocess.run(["/usr/bin/security", "-i"], input=command, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def interrupted(signum, frame):
    raise SystemExit(128 + signum)


def run():
    return subprocess.call(sys.argv[1:], stdin=subprocess.DEVNULL)


def main():
    chain = Path.home() / ".config/lorelia/signing.keychain-db"
    if not chain.exists():
        return run()
    if chain.is_symlink() or chain.stat().st_uid != os.getuid() or re.search(r'["\\\r\n]', str(chain)):
        sys.exit("Unexpected keychain path or owner.")
    with chain.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        original = keychains()
        if not original:
            sys.exit("No default user keychains found.")
        for sig in (signal.SIGHUP, signal.SIGTERM):
            signal.signal(sig, interrupted)
        try:
            unlock(chain)
            if str(chain) not in original:
                security("list-keychains", "-d", "user", "-s", str(chain), *original)
            return run()
        finally:
            try:
                security("lock-keychain", str(chain))
            finally:
                current = keychains()
                if str(chain) not in original and str(chain) in current:
                    remaining = [item for item in current if item != str(chain)]
                    security("list-keychains", "-d", "user", "-s", *(remaining or original))


if __name__ == "__main__":
    sys.exit(main())
