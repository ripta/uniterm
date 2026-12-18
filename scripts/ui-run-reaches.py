#!/usr/bin/env python3
"""Lists the processes outside the build that a UI test run opened an automation session into.

    ui-run-reaches.py --products DIR [--products DIR ...] (--since EPOCH | --log FILE) [--json OUT]
    ui-run-reaches.py --check JSON --on-outside (warn | fail)

XCTAutomationSupport gives an app one session for each testmanagerd that reaches it. An app that
holds sessions from two daemons crashes as the second run ends. A reach under one daemon is
harmless, so this names each reach on its first, harmless occurrence. See
spec/reports/20261210-ui-run-app-crash-cause.md.

The reaches come from testmanagerd's own lines, read from the unified log with `log show` over the
run's window, or from a saved compact log with --log:

- "Test session <...> pid R requested endpoint for process with pid N" is a reach. R is the runner.
- "<XCTestSession: ...> pid R <bundle>@<path> processName: X pid: N state: ..." and "Got bundle ID
  <bundle> and path <path> for pid N" give a pid its bundle ID and path. They are not reaches:
  testmanagerd logs the first for every app whose state changes.
- The runner's own test-marks lines give its bundle path ("Runner bundle:"), whether a test launched
  uniterm ("Launched uniterm"), and the test that was running ("Test start:", "Test end:").

Only a runner whose bundle sits under a --products folder counts, so another checkout's run in the
same window is left out. A process is the build's own when its path sits under a --products folder.
A pid with no path in the log counts as outside, since nothing shows it is the build's own.

The list goes to stdout. --json writes every reach, the build's own included, for later steps to
read. It is written only when the list was read whole.

Exit status: 0 when the list was read, whatever it holds. 1 when it cannot be trusted:
- `log show` failed.
- A runner launched uniterm, and no endpoint line names its session. The lines this reads may have
  been reworded.
- An endpoint line names a session that logged no runner bundle mark. A runner of this build whose
  mark is missing would otherwise pass with an empty list.
2 on a usage error.

--check reads a list that --json wrote, for a CI shard, and reports each entry outside the build.
Under GitHub Actions each one is also an annotation. Nothing can crash on CI, since each runner
starts with a new daemon. The shard's failure stands in for the danger on a developer's Mac.

--on-outside says what an entry outside the build does to the shard. With warn, it is a warning and
the check exits 0. With fail, the check exits 1, whether or not the process still runs. A list that
is missing or cannot be read holds unknown reaches. It is treated like an entry outside the build.
The owned flag is trusted only when it is exactly true.
"""

from __future__ import annotations

import argparse
import gzip
import json
import os
import re
import subprocess
import sys
import time
from dataclasses import dataclass, field

HEADER = re.compile(
    r"^(?P<time>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d+)\s+\S+\s+"
    r"(?P<process>.+?)\[(?P<pid>\d+):[0-9a-fA-F]+\]\s+\[(?P<category>[^\]]*)\]\s(?P<message>.*)$"
)

ENDPOINT = re.compile(
    r"Test session <[^>]*> pid (?P<runner>\d+) requested endpoint for process with pid (?P<pid>\d+)"
)

# A path can hold spaces, so the session line anchors on " processName: ", which ends it.
SESSION = re.compile(
    r"<XCTestSession: [^>]*> pid \d+ (?P<bundle>[^@\s]+)(?:@(?P<path>.*?))? "
    r"processName: .*? pid: (?P<pid>\d+) state: (?P<state>not running|\S+)"
    r"(?:.*? activation policy: (?P<policy>\w+))?"
)

GOT_BUNDLE = re.compile(r"Got bundle ID (?P<bundle>\S+) and path (?P<path>.*) for pid (?P<pid>\d+)$")

TEST_NAME = re.compile(r"^-\[(?P<cls>\S+) (?P<method>\S+)\]$")

MARKS_CATEGORY = "dev.uniterm.uitests:test-marks"

PREDICATE = (
    "(process == 'testmanagerd' AND (eventMessage CONTAINS 'requested endpoint for process'"
    " OR eventMessage CONTAINS ' processName: ' OR eventMessage CONTAINS 'Got bundle ID'))"
    " OR (subsystem == 'dev.uniterm.uitests' AND category == 'test-marks')"
)


@dataclass
class Runner:
    bundle: str
    launched_uniterm: bool = False
    endpoints: int = 0
    marks: list[tuple[tuple[str, int], str, str]] = field(default_factory=list)


@dataclass
class Reach:
    key: tuple[str, int]
    timestamp: str
    daemon_pid: int
    session_pid: int
    pid: int


def known(value: str | None) -> str | None:
    if value is None or value in ("", "(null)", "<private>"):
        return None

    return value


def under(path: str | None, roots: list[str]) -> bool:
    if path is None:
        return False

    real = os.path.realpath(path)
    return any(real == root or real.startswith(root + os.sep) for root in roots)


def test_name(raw: str) -> str:
    match = TEST_NAME.match(raw)
    return f"{match['cls']}.{match['method']}" if match else raw


def running_test(runner: Runner, key: tuple[str, int]) -> str:
    """Names the test the runner was in at `key`, from its own start and end marks."""
    current = None
    ended = None

    for mark_key, kind, name in runner.marks:
        if mark_key > key:
            break

        if kind == "start":
            current, ended = name, None
        elif kind == "end" and name == current:
            ended = current

    if current is None:
        return "before the first test"

    if ended is not None:
        return f"between tests, after {test_name(ended)}"

    return test_name(current)


Sighting = tuple[tuple[str, int], "str | None", "str | None", bool, "str | None"]


def identity(sightings: dict[int, list[Sighting]], pid: int, key: tuple[str, int]) -> tuple[str | None, str | None]:
    """Gives a pid its bundle ID and path from the last sighting at or before the reach.

    Pids are reused within one run, so only a sighting that precedes the reach names the process it
    reached. A sighting that says the process is not running ends that identity, so a dead process's
    path never vouches for the pid's next owner. A pid with no live sighting before the reach stays
    unresolved, which counts as outside. In the real logs read so far, every reach had one.
    """
    before = [s for s in sightings.get(pid, []) if s[0] <= key]
    if before and before[-1][3]:
        return before[-1][1], before[-1][2]

    return None, None


def activation_policy(sightings: dict[int, list[Sighting]], pid: int, key: tuple[str, int]) -> str | None:
    """Gives the activation policy the last session line logged for the process the reach found.

    Only the session lines carry it. A "Got bundle ID" line says nothing about it, so the search
    passes over those. The search stops at a line that says the process is not running, since a
    policy before that belongs to the pid's earlier owner.
    """
    for sighting in reversed([s for s in sightings.get(pid, []) if s[0] <= key]):
        if not sighting[3]:
            return None
        if sighting[4] is not None:
            return sighting[4]

    return None


def read(lines: list[str], roots: list[str]) -> dict:
    runners: dict[int, Runner] = {}
    foreign: set[str] = set()
    foreign_pids: set[int] = set()
    reaches: list[Reach] = []
    sightings: dict[int, list[Sighting]] = {}

    parsed = []
    for index, line in enumerate(lines):
        header = HEADER.match(line.rstrip("\n"))
        if header:
            parsed.append(((header["time"], index), header))

    # The compact log is close to time order, not exactly in it. Sorting by time, with the line's
    # place as the tie-break, keeps marks and reaches from one moment in the order they were logged.
    parsed.sort(key=lambda item: item[0])

    # The runners are found first, so a mark that sorts before its runner's bundle mark still counts.
    for _, header in parsed:
        message = header["message"]
        if header["category"] == MARKS_CATEGORY and message.startswith("Runner bundle: "):
            bundle = message[len("Runner bundle: ") :]
            if under(bundle, roots):
                runners.setdefault(int(header["pid"]), Runner(bundle))
            else:
                foreign.add(bundle)
                foreign_pids.add(int(header["pid"]))

    for key, header in parsed:
        message = header["message"]
        pid = int(header["pid"])

        if header["category"] == MARKS_CATEGORY:
            if message == "Launched uniterm" and pid in runners:
                runners[pid].launched_uniterm = True
            elif message.startswith("Test start: ") and pid in runners:
                runners[pid].marks.append((key, "start", message[len("Test start: ") :]))
            elif message.startswith("Test end: ") and pid in runners:
                runners[pid].marks.append((key, "end", message[len("Test end: ") :]))
            continue

        if header["process"] != "testmanagerd":
            continue

        endpoint = ENDPOINT.search(message)
        if endpoint:
            reaches.append(Reach(key, key[0], pid, int(endpoint["runner"]), int(endpoint["pid"])))
            continue

        session = SESSION.search(message)
        if session:
            # testmanagerd names the activation policy only when it is not regular. Its lines for
            # uniterm, WezTerm, Chrome, and the test-owned app carry none, and every accessory
            # process's line does. So a session line with no policy is a regular app's.
            sightings.setdefault(int(session["pid"]), []).append(
                (
                    key,
                    known(session["bundle"]),
                    known(session["path"]),
                    session["state"] != "not running",
                    session["policy"] or "regular",
                )
            )
            continue

        got = GOT_BUNDLE.search(message)
        if got:
            sightings.setdefault(int(got["pid"]), []).append(
                (key, known(got["bundle"]), known(got["path"]), True, None)
            )

    def entry(reach: Reach, test: str) -> dict:
        bundle, path = identity(sightings, reach.pid, reach.key)
        return {
            "bundle": bundle,
            "path": path,
            "pid": reach.pid,
            "test": test,
            "timestamp": reach.timestamp,
            "daemon_pid": reach.daemon_pid,
            "session_pid": reach.session_pid,
            "activation_policy": activation_policy(sightings, reach.pid, reach.key),
            "owned": under(path, roots),
        }

    entries = []
    unclaimed = []
    seen: set[tuple[int, str | None, str]] = set()
    unknown: set[int] = set()
    for reach in reaches:
        runner = runners.get(reach.session_pid)
        if runner is None:
            if reach.session_pid not in foreign_pids:
                unknown.add(reach.session_pid)
                unclaimed.append(entry(reach, f"a test session pid {reach.session_pid} that logged no runner mark"))
            continue

        runner.endpoints += 1
        listed = entry(reach, running_test(runner, reach.key))

        if (reach.pid, listed["path"], listed["test"]) in seen:
            continue
        seen.add((reach.pid, listed["path"], listed["test"]))

        entries.append(listed)

    return {
        "runners": runners,
        "entries": entries,
        "unclaimed": unclaimed,
        "foreign": sorted(foreign),
        "endpoints": sum(runner.endpoints for runner in runners.values()),
        "silent": sorted(pid for pid, runner in runners.items() if runner.launched_uniterm and runner.endpoints == 0),
        "unknown": sorted(unknown),
    }


def describe(entry: dict) -> str:
    bundle = entry.get("bundle") or "no bundle ID in the log"
    path = entry.get("path") or "no path in the log"
    return f"{bundle}, pid {entry.get('pid')}, {path}, during {entry.get('test')}, at {entry.get('timestamp')}"


def show_log(since: int, predicate: str = PREDICATE) -> list[str]:
    start = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(since))
    result = subprocess.run(
        ["log", "show", "--style", "compact", "--info", "--start", start, "--predicate", predicate],
        capture_output=True,
        text=True,
        errors="replace",
    )
    if result.returncode != 0:
        raise RuntimeError(f"log show exited {result.returncode}: {result.stderr.strip()}")

    return result.stdout.splitlines()


def load_list(path: str) -> list[dict]:
    """Reads the entries a list wrote with --json. Raises ValueError for anything else."""
    try:
        with open(path) as handle:
            data = json.load(handle)
    except FileNotFoundError:
        raise ValueError(f"{path} does not exist") from None
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError(f"{path} could not be read: {error}") from None

    entries = data.get("entries") if isinstance(data, dict) else None
    if not isinstance(entries, list):
        raise ValueError(f"{path} holds no list of entries")

    for index, entry in enumerate(entries):
        if not isinstance(entry, dict) or not isinstance(entry.get("owned"), bool):
            raise ValueError(f"{path} entry {index} does not say whether the build owns it")

    return entries


def check(path: str, on_outside: str) -> int:
    annotate = os.environ.get("GITHUB_ACTIONS") == "true"
    level = "error" if on_outside == "fail" else "warning"

    try:
        entries = load_list(path)
    except ValueError as error:
        message = f"the shard's list of reached processes is unknown: {error}"
        print(f"{level}: {message}")
        if annotate:
            print(f"::{level} title=UI run's reaches are unknown::{message}")
        return 1 if on_outside == "fail" else 0

    outside = [entry for entry in entries if entry["owned"] is not True]
    if not outside:
        print(f"The shard opened no session outside the build, in {len(entries)} reach(es).")
        return 0

    print(f"The shard opened a session into {len(outside)} process(es) outside the build:")
    for entry in outside:
        print(f"    {describe(entry)}")
        if annotate:
            print(f"::{level} title=UI run reached a process outside the build::{describe(entry)}")

    if on_outside == "fail":
        print("A shard fails on a reach outside the build, whether or not that process still runs.")
        return 1

    print("The failure is off, so the shard passes. Each entry above is a warning.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="List the processes outside the build a UI run reached.")
    parser.add_argument("--products", action="append", help="a build products folder")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--since", type=int, help="the run's start, in seconds since the epoch")
    source.add_argument("--log", help="a saved compact log, or - for stdin")
    source.add_argument("--check", help="a list that --json wrote, to report for a CI shard")
    parser.add_argument("--json", help="write every reach here as JSON")
    parser.add_argument(
        "--on-outside", choices=("warn", "fail"), help="with --check: what an entry outside the build does"
    )
    args = parser.parse_args()

    if args.check is not None:
        if args.on_outside is None:
            parser.error("--check needs --on-outside warn or --on-outside fail")
        if args.products or args.json:
            parser.error("--check reads only the list, so it takes no --products or --json")
        return check(args.check, args.on_outside)

    if args.on_outside is not None:
        parser.error("--on-outside goes only with --check")
    if not args.products:
        parser.error("--products is required to read a run's log")

    for products in args.products:
        if not os.path.isdir(products):
            print(f"error: the build products folder {products} does not exist", file=sys.stderr)
            return 2

    roots = [os.path.realpath(products) for products in args.products]

    # An earlier list must never pass for this one, so the file goes first and comes back only for a
    # list that was read whole.
    if args.json and os.path.exists(args.json):
        os.remove(args.json)

    try:
        if args.log == "-":
            lines = sys.stdin.read().splitlines()
        elif args.log is not None:
            opener = gzip.open if args.log.endswith(".gz") else open
            with opener(args.log, "rt", errors="replace") as handle:
                lines = handle.read().splitlines()
        else:
            lines = show_log(args.since)
    except (OSError, RuntimeError) as error:
        print(f"error: could not read the run's log, so its reaches are unknown: {error}", file=sys.stderr)
        return 1

    result = read(lines, roots)
    outside = [entry for entry in result["entries"] if not entry["owned"]]

    errors = []
    if result["silent"]:
        pids = ", ".join(str(pid) for pid in result["silent"])
        errors.append(
            f"runner pid {pids} launched uniterm, but no endpoint line names its session. "
            "testmanagerd's log lines may have been reworded, so this list cannot be trusted."
        )

    # A runner of this build whose bundle mark is missing or does not match the products would
    # otherwise leave every reach unread, and the list would pass empty.
    if result["unknown"]:
        pids = ", ".join(str(pid) for pid in result["unknown"])
        errors.append(
            f"endpoint lines name test session pid {pids}, which logged no runner bundle mark. "
            "Their reaches cannot be told apart from this build's, so this list cannot be trusted."
        )

    for bundle in result["foreign"]:
        print(f"Left out a runner from another build: {bundle}")

    if outside:
        print(f"The UI run opened a session into {len(outside)} process(es) outside the build:")
        for entry in outside:
            print(f"    {describe(entry)}")
        print("A reach under one testmanagerd is harmless. After the daemon restarts, the next run that")
        print("reaches the same process crashes it as the run ends.")
    elif not errors and not result["runners"]:
        print("No UI test of this build ran in this window, so no process was reached.")
    elif not errors:
        print(f"The UI run opened no session outside the build, in {result['endpoints']} endpoint request(s).")

    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1

    if args.json:
        with open(args.json, "w") as handle:
            json.dump({"entries": result["entries"]}, handle, indent=2)
            handle.write("\n")

    return 0


if __name__ == "__main__":
    sys.exit(main())
