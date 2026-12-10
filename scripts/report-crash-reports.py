#!/usr/bin/env python3
"""Summarizes the crash reports written since a marker file, and copies them out.

    report-crash-reports.py <marker> <output-dir>

A UI test run loads XCTAutomationSupport into every app it reads, and runs have crashed apps that
are not uniterm as they ended. A run that passes says nothing about that, so this names each report
the run left: the process, the exception, and the crashed thread's top frames. It reads the user's
DiagnosticReports folder, its Retired folder, and the system's.

The summary goes to stdout. A report whose process lives outside a home folder and the temporary
folder is not one of the build's own processes. Finder, testmanagerd, and an app from /Applications are examples. Under
GitHub Actions, each such report also becomes a warning annotation, so a passing job still shows
it. The build's own helpers crash on purpose in some tests, so their reports are listed without a
warning. The script never fails on a crash it finds. It exits nonzero only when it cannot run.
"""

from __future__ import annotations

import json
import os
import shutil
import sys
from pathlib import Path

REPORT_DIRS = [
    Path.home() / "Library/Logs/DiagnosticReports",
    Path.home() / "Library/Logs/DiagnosticReports/Retired",
    Path("/Library/Logs/DiagnosticReports"),
]

TOP_FRAMES = 8

BUILD_PREFIXES = ("/Users/", "/private/var/folders/", "/var/folders/")

# bug_type 309 is a crash in the .ips format. Other types, such as hangs and resource reports, are
# copied and named, but carry no crashed thread.
CRASH_BUG_TYPE = "309"


def reports_since(marker: Path) -> list[Path]:
    since = marker.stat().st_mtime
    found = []

    for folder in REPORT_DIRS:
        if not folder.is_dir():
            continue

        for path in folder.iterdir():
            if path.suffix not in (".ips", ".crash") or not path.is_file():
                continue
            if path.stat().st_mtime > since:
                found.append(path)

    return sorted(found, key=lambda p: p.stat().st_mtime)


def frame_line(frame: dict, images: list[dict]) -> str:
    index = frame.get("imageIndex")
    image = images[index].get("name", "?") if isinstance(index, int) and index < len(images) else "?"
    symbol = frame.get("symbol")

    if symbol:
        return f"{image}  {symbol} + {frame.get('symbolLocation', 0)}"

    return f"{image}  +0x{frame.get('imageOffset', 0):x}"


def summarize(path: Path) -> tuple[str, list[str], bool]:
    """Returns the report's title, its crashed thread's lines, and whether it is outside the build."""
    if path.suffix != ".ips":
        return f"{path.name}: not an .ips report, kept as is", [], True

    text = path.read_text(errors="replace")
    header_line, _, body_text = text.partition("\n")

    try:
        header = json.loads(header_line)
    except json.JSONDecodeError:
        return f"{path.name}: unreadable header", [], True

    name = header.get("app_name") or header.get("name") or path.stem
    bug_type = str(header.get("bug_type", "?"))

    if bug_type != CRASH_BUG_TYPE:
        return f"{name}: report type {bug_type}, not a crash ({path.name})", [], False

    try:
        body = json.loads(body_text)
    except json.JSONDecodeError:
        return f"{name}: crash with an unreadable body ({path.name})", [], True

    # The report writes a path under a home folder as /Users/USER, so the build's products, which
    # live in DerivedData, start with /Users/. A test run's temporary copy of xctest lives in the
    # per-user temporary folder.
    proc_path = body.get("procPath", "")
    outside = not proc_path.startswith(BUILD_PREFIXES)

    exception = body.get("exception", {})
    what = " ".join(str(exception.get(k)) for k in ("type", "signal", "subtype") if exception.get(k))
    where = "outside the build" if outside else "the build's own"
    title = f"{name} crashed, {where}: {what or 'unknown exception'} ({path.name})"

    threads = body.get("threads", [])
    faulting = body.get("faultingThread")
    if not isinstance(faulting, int) or faulting >= len(threads):
        return title, [f"path {proc_path}", "no crashed thread recorded"], outside

    thread = threads[faulting]
    images = body.get("usedImages", [])
    lines = [f"path {proc_path}", f"thread {faulting}, queue {thread.get('queue', '?')}"]
    lines += [frame_line(f, images) for f in thread.get("frames", [])[:TOP_FRAMES]]

    return title, lines, outside


def main() -> int:
    if len(sys.argv) != 3:
        print(f"usage: {sys.argv[0]} <marker> <output-dir>", file=sys.stderr)
        return 2

    marker = Path(sys.argv[1])
    out = Path(sys.argv[2])

    if not marker.is_file():
        print(f"error: marker {marker} does not exist, so no window to read reports from", file=sys.stderr)
        return 2

    reports = reports_since(marker)
    if not reports:
        print("No crash reports were written since the marker.")
        return 0

    out.mkdir(parents=True, exist_ok=True)
    annotate = os.environ.get("GITHUB_ACTIONS") == "true"

    print(f"{len(reports)} crash report(s) were written since the marker:")
    for path in reports:
        shutil.copy2(path, out / path.name)
        title, lines, outside = summarize(path)

        print(f"\n{title}")
        for line in lines:
            print(f"    {line}")

        if annotate and outside:
            detail = "%0A".join([title, *lines])
            print(f"::warning title=Crash report during the UI tests::{detail}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
