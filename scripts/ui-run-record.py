#!/usr/bin/env python3
"""Keeps the per-user record of apps outside the build that UI runs reached, and stops a run that
would crash one.

    ui-run-record.py start --record DIR --products DIR [--products DIR ...] --since EPOCH
    ui-run-record.py finish --record DIR --products DIR [--products DIR ...] --since EPOCH --marker FILE

XCTAutomationSupport gives an app one session for each testmanagerd that reaches it. A second session
from a later daemon leaves the first one's handler behind, and the app crashes as that run ends. So
an app a run reached stays at risk for as long as it outlives the daemon that reached it. See
spec/reports/20261210-ui-run-app-crash-cause.md.

start runs once a run holds the screen. It reads the window of each run that left a marker and never
finished, such as one ended by SIGKILL, and records its reaches. It prunes the apps that no longer
run. Then it refuses the run while a recorded app still runs and the daemon that reached it does not.
Otherwise it leaves this run's marker and prints its path on stdout. A daemon exits by itself after
about an hour idle, so the refusal follows any idle gap while a reached app stays open.

finish runs from the run's exit trap, on every exit path. It reads the run's own window, records
each app outside the build that is still running, and removes the run's marker. It says to reopen
each app it recorded now, while its one session is harmless.

The record is DIR/record.json, behind its own lock, DIR/record.lock. Each write goes to a temporary
file that is then renamed into place. The screen lock cannot guard it: lockf releases that lock on
SIGTERM to the process group while the exit trap still runs.

Record format 1 is {"format": 1, "entries": [...]}. An entry keeps the app's pid and start time, its
bundle ID and path from the log, its executable and activation policy, and the pid and start time of
the daemon that reached it. Start times are seconds since the epoch. Fields are only added. A writer
keeps every field it does not know, on the record and on each entry. A field that is missing or has
the wrong type reads as the value that stops the run. A record with a higher format refuses.

Exit status: 0 when the step did its work. 1 when start refuses the run, or finish could not record
the run's reaches. 2 on a usage error.
"""

from __future__ import annotations

import argparse
import fcntl
import importlib.util
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import uuid
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path

FORMAT = 1
MARKER_FORMAT = 1

# Each run logs this line, with its marker's token, through logger at the default level, the level of
# testmanagerd's endpoint lines. A window whose line the log no longer holds has aged out of it.
WITNESS = "uniterm UI run window start"

# The list's script is imported for its parser. Its bytecode would otherwise land in the checkout.
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location("ui_run_reaches", Path(__file__).with_name("ui-run-reaches.py"))
reaches = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = reaches
_spec.loader.exec_module(reaches)

PREDICATE = f"({reaches.PREDICATE}) OR (process == 'logger' AND eventMessage CONTAINS '{WITNESS}')"

PS_LINE = re.compile(
    r"^\s*(?P<pid>\d+)\s+(?P<uid>\d+)\s+(?P<start>\w{3}\s+\w{3}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2}\s+\d{4})\s+(?P<command>.*)$"
)

SCANNED_FIELD = re.compile(r'"(?:bundle|path|executable)"\s*:\s*"((?:[^"\\]|\\.)*)"')

SERVICE_LINE = re.compile(r"^(?P<pid>\d+)\s+\S+\s+(?P<label>\S+)$")


class Refusal(Exception):
    """A start that must not run, or a finish that could not record. The text says why."""


@dataclass
class Process:
    uid: int
    start: int
    command: str


def integer(entry: dict, key: str) -> int | None:
    value = entry.get(key)
    return value if isinstance(value, int) and not isinstance(value, bool) else None


def text(entry: dict, key: str) -> str | None:
    value = entry.get(key)
    return value if isinstance(value, str) and value else None


def epoch(timestamp: str | None) -> int | None:
    """Reads a compact log timestamp, in local time, to whole seconds."""
    try:
        return int(time.mktime(time.strptime(timestamp[:19], "%Y-%m-%d %H:%M:%S")))
    except (TypeError, ValueError):
        return None


def processes() -> dict[int, Process]:
    result = subprocess.run(
        ["ps", "-A", "-o", "pid=,uid=,lstart=,comm="],
        capture_output=True,
        text=True,
        errors="replace",
        env={**os.environ, "LC_ALL": "C"},
    )
    if result.returncode != 0:
        raise Refusal(f"ps exited {result.returncode}, so no app can be checked: {result.stderr.strip()}")

    table = {}
    for line in result.stdout.splitlines():
        match = PS_LINE.match(line)
        if not match:
            continue
        try:
            start = int(time.mktime(time.strptime(" ".join(match["start"].split()), "%a %b %d %H:%M:%S %Y")))
        except ValueError:
            continue
        table[int(match["pid"])] = Process(int(match["uid"]), start, match["command"])

    # An empty table would prune every entry and pass every run.
    if not table:
        raise Refusal("ps listed no process, so no app can be checked")

    return table


def is_daemon(process: Process | None) -> bool:
    return process is not None and process.uid == os.getuid() and os.path.basename(process.command) == "testmanagerd"


def info_of(command: str) -> dict | None:
    """Gives the Info.plist of the bundle whose executable is `command`, or None when it cannot be read."""
    if not os.path.isabs(command):
        return None

    for parent in Path(command).parents:
        info = parent / "Contents" / "Info.plist"
        if parent.suffix and info.is_file():
            try:
                with open(info, "rb") as handle:
                    value = plistlib.load(handle)
            except (OSError, plistlib.InvalidFileException, ValueError):
                return None
            return value if isinstance(value, dict) else None

    return None


def bundle_of(command: str) -> str | None:
    """Gives the bundle ID of the app whose executable is `command`, or None when it cannot be read."""
    info = info_of(command)
    value = info.get("CFBundleIdentifier") if info is not None else None
    return value if isinstance(value, str) else None


def declared_policy(command: str | None) -> str | None:
    """Gives the activation policy an app's Info.plist declares, or None when it cannot be read.

    An app is regular unless its Info.plist sets LSUIElement or LSBackgroundOnly. An app can change
    its policy while it runs, so this stands in only where the log gave none.
    """
    info = info_of(command) if command is not None else None
    if info is None:
        return None

    if info.get("LSBackgroundOnly") in (True, "1", "YES"):
        return "prohibited"
    if info.get("LSUIElement") in (True, "1", "YES"):
        return "accessory"
    return "regular"


def within(command: str, path: str) -> bool:
    return command == path or command.startswith(path.rstrip("/") + "/")


def still_runs(entry: dict, table: dict[int, Process]) -> bool:
    """Says whether the app an entry names still runs. A missing field cannot rule it out."""
    pid = integer(entry, "pid")
    if pid is None:
        return True

    process = table.get(pid)
    if process is None:
        return False

    start = integer(entry, "start")
    if start is not None and process.start != start:
        return False

    bundle = text(entry, "bundle")
    if bundle is not None:
        current = bundle_of(process.command)
        return current is None or current == bundle

    path = text(entry, "path")
    if path is not None and os.path.isabs(process.command):
        return within(process.command, path)

    return True


def daemon_runs(entry: dict, table: dict[int, Process]) -> bool:
    """Says whether the daemon that reached an entry's app is still the one running."""
    pid = integer(entry, "daemon_pid")
    start = integer(entry, "daemon_start")
    if pid is None or start is None:
        return False

    process = table.get(pid)
    return is_daemon(process) and process.start == start


def key(entry: dict) -> tuple:
    return tuple(integer(entry, field) for field in ("pid", "start", "daemon_pid", "daemon_start"))


def merge(entries: list[dict], additions: list[dict]) -> None:
    """Adds each new entry. An entry already there keeps its fields, unknown ones included."""
    index = {key(entry): entry for entry in entries}
    for addition in additions:
        existing = index.get(key(addition))
        if existing is None:
            entries.append(addition)
            index[key(addition)] = addition
            continue

        for field, value in addition.items():
            existing.setdefault(field, value)


def recorded(result: dict, table: dict[int, Process]) -> list[dict]:
    """Turns a window's reaches into entries, for the apps outside the build that still run.

    A process that started after its reach is the pid's next owner, so the app reached has exited.
    The daemon's start time is kept only while that daemon still runs and started before the reach.
    Without it, the entry stops the next run, since nothing shows the daemon is the current one.
    """
    entries = []
    for reach in result["entries"] + result["unclaimed"]:
        if reach["owned"] is True:
            continue

        process = table.get(reach["pid"])
        reached = epoch(reach.get("timestamp"))
        if process is None or (reached is not None and process.start > reached):
            continue

        daemon = table.get(reach["daemon_pid"])
        daemon_start = None
        if is_daemon(daemon) and (reached is None or daemon.start <= reached):
            daemon_start = daemon.start

        entry = {
            "pid": reach["pid"],
            "start": process.start,
            "bundle": reach.get("bundle"),
            "path": reach.get("path"),
            "executable": process.command,
            "activation_policy": reach.get("activation_policy"),
            "daemon_pid": reach["daemon_pid"],
            "daemon_start": daemon_start,
            "test": reach.get("test"),
            "reached": reach.get("timestamp"),
        }
        entries.append({field: value for field, value in entry.items() if value is not None})

    return entries


def scan(raw: bytes) -> list[str]:
    found = []
    for match in SCANNED_FIELD.finditer(raw.decode("utf-8", errors="replace")):
        value = match[1]
        if value not in found:
            found.append(value)
    return found


def unreadable(path: Path, reason: str, raw: bytes) -> Refusal:
    lines = [f"error: the record of reached apps, {path}, cannot be read: {reason}."]
    lines.append("A UI run does not start without it, since it names the apps a run must not reach.")
    found = scan(raw)
    if found:
        lines.append("A plain scan of the file finds these bundle IDs and paths:")
        lines.extend(f"    {value}" for value in found)
    else:
        lines.append("A plain scan of the file finds no bundle ID or path.")
    lines.append("After a logout or a restart, no entry in it can match a running app, so the file is safe to")
    lines.append("delete then. Only the user deletes it.")
    return Refusal("\n".join(lines))


def load_record(path: Path) -> dict:
    try:
        raw = path.read_bytes()
    except FileNotFoundError:
        return {"format": FORMAT, "entries": []}
    except OSError as error:
        raise unreadable(path, str(error), b"") from None

    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise unreadable(path, str(error), raw) from None

    if not isinstance(data, dict):
        raise unreadable(path, "it holds no JSON object", raw)

    number = integer(data, "format")
    if number is None or number < 1:
        raise unreadable(path, "it holds no format number", raw)

    if number > FORMAT:
        raise Refusal(
            f"error: the record of reached apps, {path}, is in format {number}, and this checkout reads only up to "
            f"format {FORMAT}.\nA newer checkout wrote it. Run the UI tests from an up-to-date checkout."
        )

    entries = data.get("entries")
    if not isinstance(entries, list) or not all(isinstance(entry, dict) for entry in entries):
        raise unreadable(path, "its entries are not a list of objects", raw)

    return data


def write_atomically(path: Path, data: dict) -> None:
    descriptor, temporary = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(descriptor, "w") as handle:
            json.dump(data, handle, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    except BaseException:
        Path(temporary).unlink(missing_ok=True)
        raise


def save_record(path: Path, data: dict, table: dict[int, Process]) -> None:
    data["format"] = FORMAT
    data["entries"] = [entry for entry in data["entries"] if still_runs(entry, table)]
    try:
        write_atomically(path, data)
    except OSError as error:
        raise Refusal(f"error: the record of reached apps, {path}, could not be written: {error}") from None


@contextmanager
def locked(record: Path):
    """Holds the record's own lock. A writer that has to wait says so first."""
    with open(record / "record.lock", "a") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Waiting for another UI run to finish writing the record of reached apps.", file=sys.stderr, flush=True)
            fcntl.flock(handle, fcntl.LOCK_EX)
        yield


def services() -> dict[int, str] | None:
    """Maps each running launchd job's pid in this user's GUI domain to its label."""
    result = subprocess.run(
        ["launchctl", "print", f"gui/{os.getuid()}"], capture_output=True, text=True, errors="replace"
    )
    if result.returncode != 0:
        return None

    labels = {}
    inside = False
    for line in result.stdout.splitlines():
        stripped = line.strip()
        if stripped == "services = {":
            inside = True
        elif inside and stripped == "}":
            break
        elif inside:
            match = SERVICE_LINE.match(stripped)
            if match and int(match["pid"]) > 0:
                labels[int(match["pid"])] = match["label"]

    return labels


def step(entry: dict, labels: dict[int, str] | None) -> str:
    """Says how the user clears an app's session, by the kind of process it is.

    launchd names an app Launch Services opened "application.<bundle>.<n>.<n>". Restarting that job
    does not reopen the app, so only another label counts as a job launchd starts again.

    The policy comes from the session line. A reach the log named only through a "Got bundle ID"
    line has none, and neither does an entry recorded before session lines with no policy read as
    regular. For an app Launch Services opened, its Info.plist then gives the policy. Without that
    label, nothing shows the process is an app, so its kind stays unknown.
    """
    pid = integer(entry, "pid")
    label = labels.get(pid) if labels is not None and pid is not None else None
    if label is not None and not label.startswith("application."):
        return f"restart it with: launchctl kickstart -k gui/{os.getuid()}/{label}"

    policy = text(entry, "activation_policy")
    if policy is None and label is not None:
        policy = declared_policy(text(entry, "executable"))

    if policy == "regular":
        return "quit it and open it again"

    return (
        "log out and back in. It has no way to quit, or its kind is unknown. Ending it by hand could end the login "
        "session"
    )


def describe(entry: dict) -> str:
    def number(field: str) -> str:
        value = integer(entry, field)
        return "unknown" if value is None else str(value)

    name = text(entry, "bundle") or text(entry, "path") or text(entry, "executable") or "an app with no name in the record"
    parts = [name, f"pid {number('pid')}"]
    if text(entry, "bundle") and text(entry, "path"):
        parts.append(text(entry, "path"))
    parts.append(f"reached by testmanagerd pid {number('daemon_pid')}")
    if text(entry, "test"):
        parts.append(f"during {text(entry, 'test')}")
    if text(entry, "reached"):
        parts.append(f"at {text(entry, 'reached')}")
    return ", ".join(parts)


@dataclass
class Marker:
    path: Path
    since: int
    products: list[str]
    token: str


def load_marker(path: Path) -> Marker:
    try:
        data = json.loads(path.read_text())
    except FileNotFoundError:
        raise
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise Refusal(stuck(path, f"it cannot be read: {error}")) from None

    if not isinstance(data, dict):
        raise Refusal(stuck(path, "it holds no JSON object"))

    number = integer(data, "format")
    if number is not None and number > MARKER_FORMAT:
        raise Refusal(
            f"error: the run marker {path} is in format {number}, and this checkout reads only up to format "
            f"{MARKER_FORMAT}.\nA newer checkout wrote it. Run the UI tests from an up-to-date checkout."
        )

    since = integer(data, "since")
    products = data.get("products")
    token = text(data, "token")
    if number is None or since is None or token is None or not isinstance(products, list):
        raise Refusal(stuck(path, "it is missing its format, window start, products, or token"))

    return Marker(path, since, [str(item) for item in products], token)


def stuck(marker: Path, reason: str) -> str:
    return "\n".join(
        [
            f"error: a UI run left the marker {marker}, and its window cannot be read: {reason}.",
            "That run ended before it recorded the apps it reached, so a run that starts now could crash one.",
            "After a logout or a restart, nothing that run reached can still hold its session, so the marker is",
            "safe to delete then. Only the user deletes it.",
        ]
    )


def read_window(since: int, products: list[str], token: str | None, marker: Path | None) -> tuple[dict, bool]:
    """Reads a run's reaches from the log, and says whether the log still holds the window's start."""
    try:
        lines = reaches.show_log(since, PREDICATE)
    except (OSError, RuntimeError) as error:
        if marker is not None:
            raise Refusal(stuck(marker, f"the log could not be read: {error}")) from None
        raise Refusal(f"error: the run's log could not be read, so its reaches are unknown: {error}") from None

    roots = [os.path.realpath(products_dir) for products_dir in products]
    result = reaches.read(lines, roots)

    if result["silent"]:
        pids = ", ".join(str(pid) for pid in result["silent"])
        reason = (
            f"runner pid {pids} launched uniterm, but no endpoint line names its session, so the log may have "
            "been reworded and its reaches are unknown"
        )
        raise Refusal(stuck(marker, reason) if marker else f"error: {reason}.")

    witnessed = token is not None and any(token in line for line in lines)
    return result, witnessed


def leftover_markers(record: Path) -> list[Path]:
    return sorted((record / "markers").glob("*.json"))


def start(record: Path, products: list[str], since: int) -> int:
    path = record / "record.json"
    markers = record / "markers"
    markers.mkdir(parents=True, exist_ok=True)

    with locked(record):
        data = load_record(path)

        windows = []
        for marker_path in leftover_markers(record):
            try:
                marker = load_marker(marker_path)
            except FileNotFoundError:
                continue

            result, witnessed = read_window(marker.since, marker.products, marker.token, marker.path)
            if not witnessed:
                raise Refusal(
                    stuck(
                        marker.path,
                        f"the log no longer holds the line that run logged at its start, at "
                        f"{time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(marker.since))}, so that window has aged "
                        "out of the system log",
                    )
                )
            windows.append((marker, result))

        table = processes()
        for _, result in windows:
            merge(data["entries"], recorded(result, table))

        # A marker goes only once the reaches of its window are written.
        if windows or not all(still_runs(entry, table) for entry in data["entries"]):
            save_record(path, data, table)
            for marker, _ in windows:
                marker.path.unlink(missing_ok=True)

        stopping = [entry for entry in data["entries"] if still_runs(entry, table) and not daemon_runs(entry, table)]
        if stopping:
            raise Refusal(refusal(stopping, table, path))

        # The log line goes first. A kill between the two steps then leaves only a harmless line, never a
        # marker whose window would read as aged out.
        token = str(uuid.uuid4())
        logged = subprocess.run(["logger", "-t", "uniterm-ui-run", f"{WITNESS} {token}"], capture_output=True, text=True)
        if logged.returncode != 0:
            raise Refusal(
                f"error: logger exited {logged.returncode}, so this run's window could not be marked in the log: "
                f"{logged.stderr.strip()}"
            )

        own = markers / f"run-{since}-{os.getppid()}-{token[:8]}.json"
        write_atomically(own, {"format": MARKER_FORMAT, "since": since, "products": products, "token": token})

    print(own)
    return 0


def refusal(stopping: list[dict], table: dict[int, Process], path: Path) -> str:
    labels = services()
    current = sorted(pid for pid, process in table.items() if is_daemon(process))

    lines = ["error: this UI run does not start, since it could crash an app outside the build."]
    lines.append("An earlier testmanagerd opened an automation session into each app below, and that daemon no longer")
    lines.append("runs. The next run that reaches the app crashes it as the run ends. The app keeps the session until")
    lines.append("it quits, so reopening it clears the stop:")
    for entry in stopping:
        lines.append(f"    {describe(entry)}")
        lines.append(f"        To clear it, {step(entry, labels)}.")

    if current:
        lines.append(f"The current testmanagerd is pid {', '.join(str(pid) for pid in current)}.")
    else:
        lines.append("No testmanagerd runs now, so the next run starts a new one.")

    lines.append(f"Then run again. The record is {path}. Do not delete or edit it.")
    return "\n".join(lines)


def finish(record: Path, products: list[str], since: int, marker: Path) -> int:
    path = record / "record.json"

    with locked(record):
        data = load_record(path)

        # A run that SIGTERM ended releases the screen lock while this trap still runs. A queued run's
        # start may then read this run's marker as a leftover, and remove it once its window is written.
        token = None
        note = None
        try:
            token = load_marker(marker).token
        except FileNotFoundError:
            note = f"This run's marker was already read by another run: {marker}."
        except Refusal:
            note = f"warning: this run's marker cannot be read, so its log line was not checked: {marker}."

        result, witnessed = read_window(since, products, token, None)
        table = processes()
        added = recorded(result, table)
        merge(data["entries"], added)
        save_record(path, data, table)
        marker.unlink(missing_ok=True)

    if note is not None:
        print(note, file=sys.stderr)
    elif not witnessed:
        print(
            f"warning: the log holds no '{WITNESS}' line for this run. A run that ends by SIGKILL could then not be "
            "recorded later, and the next start would refuse.",
            file=sys.stderr,
        )

    if added:
        labels = services()
        print("Reopen each app below now, while its one automation session is harmless.", file=sys.stderr)
        print("testmanagerd restarts after about an hour idle. After that, a UI run refuses to start while the app", file=sys.stderr)
        print("still runs:", file=sys.stderr)
        for entry in added:
            print(f"    {describe(entry)}", file=sys.stderr)
            print(f"        To reopen it, {step(entry, labels)}.", file=sys.stderr)

    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Keep the record of apps a UI run reached, and stop a run that would crash one.")
    parser.add_argument("step", choices=("start", "finish"))
    parser.add_argument("--record", required=True, help="the record's folder")
    parser.add_argument("--products", action="append", required=True, help="a build products folder")
    parser.add_argument("--since", type=int, required=True, help="the run's start, in seconds since the epoch")
    parser.add_argument("--marker", help="with finish: the marker start left for this run")
    args = parser.parse_args()

    if args.step == "finish" and args.marker is None:
        parser.error("finish needs --marker")
    if args.step == "start" and args.marker is not None:
        parser.error("--marker goes only with finish")

    record = Path(args.record)
    products = [os.path.realpath(products_dir) for products_dir in args.products]

    try:
        record.mkdir(parents=True, exist_ok=True)
        if args.step == "start":
            return start(record, products, args.since)
        return finish(record, products, args.since, Path(args.marker))
    except Refusal as refused:
        print(refused, file=sys.stderr)
        return 1
    except OSError as error:
        print(f"error: the record of reached apps in {record} could not be used: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
