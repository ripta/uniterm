#!/usr/bin/env python3
"""Summarizes the crash reports written since a marker file, and copies them out.

    report-crash-reports.py <marker> <output-dir> --products DIR [--products DIR ...]
        [--reports-dir DIR ...] [--fail-on-app-crash]

A UI test run loads XCTAutomationSupport into every app it reads, and runs have crashed apps that
are not uniterm as they ended. A run that passes says nothing about that, so this names each report
the run left: the process, the exception, and the crashed thread's top frames. It reads the user's
DiagnosticReports folder, its Retired folder, and the system's.

The summary goes to stdout. A report whose process is not one of the build's own is outside the
build. Finder, testmanagerd, and an app from /Applications or ~/Applications are examples. Under
GitHub Actions, each such report also becomes a warning annotation, so a passing job still shows
it. The build's own helpers crash on purpose in some tests, so their reports are listed without a
warning.

The script fails on a crash only with --fail-on-app-crash, and then only for a crash of uniterm
itself, the app under test. The app never ends on purpose by crashing, so a run that left such a
report lost its app, whatever its tests said. The exit status is 3 then. Any other crash is listed
and does not fail the run. The exit status is 2 when the script cannot run.

--reports-dir replaces the folders that are read, such as with reports a VM run copied out.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import struct
import sys
import uuid as uuid_module
from pathlib import Path

REPORT_DIRS = [
    Path.home() / "Library/Logs/DiagnosticReports",
    Path.home() / "Library/Logs/DiagnosticReports/Retired",
    Path("/Library/Logs/DiagnosticReports"),
]

TOP_FRAMES = 8

# A report redacts a path under a home folder or the per-user temporary folder to one of these, then
# "*/" and the executable's name, as in /Users/USER/*/wezterm-gui.
REDACTED_PREFIXES = ("/Users/USER/*/", "/private/var/folders/*/", "/var/folders/*/")

# bug_type 309 is a crash in the .ips format. Other types, such as hangs and resource reports, are
# copied and named, but carry no crashed thread.
CRASH_BUG_TYPE = "309"

# The app under test. A report names its process as the executable's name.
APP_PROCESS = "uniterm"

APP_CRASH_EXIT = 3


def reports_since(marker: Path, folders: list[Path] | None = None) -> list[Path]:
    since = marker.stat().st_mtime
    found = []

    for folder in folders if folders is not None else REPORT_DIRS:
        if not folder.is_dir():
            continue

        for path in folder.iterdir():
            if path.suffix not in (".ips", ".crash") or not path.is_file():
                continue
            if path.stat().st_mtime > since:
                found.append(path)

    return sorted(found, key=lambda p: p.stat().st_mtime)


MH_MAGIC_64 = 0xFEEDFACF
MH_MAGIC = 0xFEEDFACE
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
LC_UUID = 0x1B


def macho_uuids(path: str) -> set[str]:
    """Returns the LC_UUID of each Mach-O slice in the file, or nothing for any other file.

    A universal file holds one slice per architecture, each with its own UUID.
    """
    try:
        with open(path, "rb") as handle:
            head = handle.read(8)
            if len(head) < 8:
                return set()

            magic = struct.unpack(">I", head[:4])[0]
            if magic in (FAT_MAGIC, FAT_MAGIC_64):
                count = struct.unpack(">I", head[4:8])[0]
                entry = 32 if magic == FAT_MAGIC_64 else 20
                offsets = []
                for index in range(count):
                    handle.seek(8 + index * entry)
                    raw = handle.read(entry)
                    if len(raw) < entry:
                        return set()
                    if magic == FAT_MAGIC_64:
                        offsets.append(struct.unpack(">Q", raw[8:16])[0])
                    else:
                        offsets.append(struct.unpack(">I", raw[8:12])[0])
            else:
                offsets = [0]

            found = set()
            for offset in offsets:
                uuid = slice_uuid(handle, offset)
                if uuid:
                    found.add(uuid)
            return found
    except OSError:
        return set()


def slice_uuid(handle, offset: int) -> str | None:
    handle.seek(offset)
    header = handle.read(32)
    if len(header) < 28:
        return None

    magic = struct.unpack("<I", header[:4])[0]
    if magic not in (MH_MAGIC_64, MH_MAGIC):
        return None

    ncmds, sizeofcmds = struct.unpack("<II", header[16:24])
    handle.seek(offset + (32 if magic == MH_MAGIC_64 else 28))
    commands = handle.read(sizeofcmds)

    position = 0
    for _ in range(ncmds):
        if position + 8 > len(commands):
            return None
        cmd, size = struct.unpack("<II", commands[position : position + 8])
        if cmd == LC_UUID and position + 24 <= len(commands):
            return str(uuid_module.UUID(bytes=commands[position + 8 : position + 24]))
        if size < 8:
            return None
        position += size

    return None


class Products:
    """The build's products, which decide whether a crashed process is the build's own.

    A process is the build's own when its path sits under a products folder. A home folder's path
    alone proves nothing, since an app in ~/Applications sits under one too.

    A report redacts paths under home folders, and DerivedData lives in one. A redacted report still
    names the main image's UUID. So a redacted process counts as the build's own when that UUID is
    the LC_UUID of an executable in the products. A user's app that shares an executable name with
    one of the build's has another UUID, so it counts as outside. A process xctest started also
    counts as the build's own, as xctest starts the package tests' helpers, which live outside these
    products.
    """

    def __init__(self, folders: list[str]) -> None:
        self.roots = [os.path.realpath(folder) for folder in folders]
        self.uuids: set[str] = set()

        for root in self.roots:
            for folder, _, files in os.walk(root):
                for name in files:
                    path = os.path.join(folder, name)
                    if os.path.isfile(path) and not os.path.islink(path) and os.stat(path).st_mode & 0o111:
                        self.uuids |= macho_uuids(path)

    def owns(self, proc_path: str, parent: str, image_uuid: str) -> bool:
        if proc_path.startswith(REDACTED_PREFIXES):
            return parent == "xctest" or image_uuid.lower() in self.uuids

        if not proc_path:
            return False

        real = os.path.realpath(proc_path)
        return any(real == root or real.startswith(root + os.sep) for root in self.roots)


def main_image_uuid(body: dict, proc_path: str) -> str:
    """Returns the UUID of the report's main image: the one at the process's path, else the first."""
    images = body.get("usedImages", [])
    for image in images:
        if image.get("path") == proc_path and image.get("uuid"):
            return str(image["uuid"])

    if images and images[0].get("uuid"):
        return str(images[0]["uuid"])

    return ""


def frame_line(frame: dict, images: list[dict]) -> str:
    index = frame.get("imageIndex")
    image = images[index].get("name", "?") if isinstance(index, int) and index < len(images) else "?"
    symbol = frame.get("symbol")

    if symbol:
        return f"{image}  {symbol} + {frame.get('symbolLocation', 0)}"

    return f"{image}  +0x{frame.get('imageOffset', 0):x}"


def summarize(path: Path, products: Products) -> tuple[str, list[str], bool]:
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

    proc_path = body.get("procPath", "")
    outside = not products.owns(proc_path, body.get("parentProc", ""), main_image_uuid(body, proc_path))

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


def is_app_crash(path: Path) -> bool:
    """Whether the report is a crash of uniterm itself, not of a helper or of the test runner."""
    if path.suffix == ".crash":
        return path.name.startswith(f"{APP_PROCESS}-")

    if path.suffix != ".ips":
        return False

    header_line, _, body_text = path.read_text(errors="replace").partition("\n")

    try:
        header = json.loads(header_line)
        body = json.loads(body_text)
    except json.JSONDecodeError:
        # A report that cannot be read still carries the process name in its file name.
        return path.name.startswith(f"{APP_PROCESS}-")

    if str(header.get("bug_type", "?")) != CRASH_BUG_TYPE:
        return False

    return APP_PROCESS in (header.get("app_name"), body.get("procName"))


def main() -> int:
    parser = argparse.ArgumentParser(description="Summarize the crash reports written since a marker.")
    parser.add_argument("marker", help="a file whose modification time starts the window")
    parser.add_argument("output", help="the folder the reports are copied into")
    parser.add_argument("--products", action="append", required=True, help="a build products folder")
    parser.add_argument(
        "--reports-dir", action="append", type=Path, help="a folder to read instead of the default folders"
    )
    parser.add_argument(
        "--fail-on-app-crash", action="store_true", help=f"exit {APP_CRASH_EXIT} when uniterm itself crashed"
    )
    args = parser.parse_args()

    marker = Path(args.marker)
    out = Path(args.output)

    # A build that failed early leaves no products, so nothing of it could have run or crashed.
    for folder in args.products:
        if not os.path.isdir(folder):
            print(f"The build products folder {folder} does not exist, so no crash there is the build's own.")

    products = Products(args.products)

    if not marker.is_file():
        print(f"error: marker {marker} does not exist, so no window to read reports from", file=sys.stderr)
        return 2

    reports = reports_since(marker, args.reports_dir)
    if not reports:
        print("No crash reports were written since the marker.")
        return 0

    out.mkdir(parents=True, exist_ok=True)
    annotate = os.environ.get("GITHUB_ACTIONS") == "true"

    print(f"{len(reports)} crash report(s) were written since the marker:")
    app_crashes = []
    for path in reports:
        if is_app_crash(path):
            app_crashes.append(path)

        shutil.copy2(path, out / path.name)
        title, lines, outside = summarize(path, products)

        print(f"\n{title}")
        for line in lines:
            print(f"    {line}")

        if annotate and outside:
            detail = "%0A".join([title, *lines])
            print(f"::warning title=Crash report during the UI tests::{detail}")

    if app_crashes and args.fail_on_app_crash:
        names = ", ".join(path.name for path in app_crashes)
        print(f"\nerror: uniterm itself crashed during the run: {names}", file=sys.stderr)
        return APP_CRASH_EXIT

    return 0


if __name__ == "__main__":
    sys.exit(main())
