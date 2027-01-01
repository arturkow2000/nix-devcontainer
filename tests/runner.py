# Runs container tests in parallel. Output of a test is shown only if it fails.
# See default.nix for how to use it.

from argparse import ArgumentParser
from concurrent.futures import ThreadPoolExecutor, as_completed
from fnmatch import fnmatch
from threading import Event, Lock
from time import monotonic
import json
import os
import subprocess
import sys


class Status:
    """Prints results, on terminals also shows which tests are running."""

    def __init__(self):
        self.lock = Lock()
        self.running = []
        self.tty = sys.stdout.isatty()

    def _redraw(self):
        if self.tty and self.running:
            line = f"running: {', '.join(self.running)}"
            width = os.get_terminal_size().columns - 1
            print(line[:width], end="", flush=True)

    def _clear(self):
        if self.tty:
            print("\r\033[K", end="")

    def start(self, name: str):
        with self.lock:
            self._clear()
            self.running.append(name)
            self._redraw()

    def finish(self, name: str, message: str):
        with self.lock:
            self._clear()
            self.running.remove(name)
            print(message, flush=True)
            self._redraw()


def main():
    parser = ArgumentParser(prog="test-all")
    parser.add_argument("tests", help="JSON file mapping test name to its executable")
    parser.add_argument(
        "patterns", nargs="*", help="Run only matching tests, e.g. 'cc-*'"
    )
    parser.add_argument("-j", "--jobs", type=int, default=min(8, os.cpu_count() or 1))
    args = parser.parse_args()

    with open(args.tests) as f:
        tests = json.load(f)
    if args.patterns:
        tests = {
            name: exe
            for name, exe in tests.items()
            if any(fnmatch(name, pattern) for pattern in args.patterns)
        }
    if not tests:
        print("No tests match", file=sys.stderr)
        return 1

    status = Status()
    interrupted = Event()

    def run(name: str, exe: str) -> bool:
        if interrupted.is_set():
            return False
        status.start(name)
        start = monotonic()
        result = subprocess.run(
            [exe],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        ok = result.returncode == 0
        if interrupted.is_set():
            status.finish(name, f"=== {name}: interrupted")
            return False
        message = f"=== {name}: {'ok' if ok else 'FAILED'} ({monotonic() - start:.1f}s)"
        if not ok:
            message += "\n" + result.stdout.decode(errors="replace").rstrip()
        status.finish(name, message)
        return ok

    start = monotonic()
    with ThreadPoolExecutor(args.jobs) as pool:
        futures = {pool.submit(run, name, exe): name for name, exe in tests.items()}
        try:
            failed = sorted(futures[f] for f in as_completed(futures) if not f.result())
        except KeyboardInterrupt:
            # Tests got the signal too, let them clean up but don't start new ones.
            interrupted.set()
            pool.shutdown(cancel_futures=True)
            return 130

    print(
        f"{len(tests) - len(failed)}/{len(tests)} passed in {monotonic() - start:.1f}s"
    )
    if failed:
        print(f"Failed tests: {' '.join(failed)}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
