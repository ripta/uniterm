#!/usr/bin/env python3
"""Copies the screenshots UI tests kept for review into the content folder's reviews/, as lossless WebP.

    python3 collect-reviews.py --content <content folder> [--repo <uniterm checkout>] [--commit <sha>]
                               [--report <folder>] [<path to .xcresult>]

A UI test keeps a screenshot for review by attaching it with the name `review--<check-id>--<screenshot-name>`. This
script reads an .xcresult, the newest one under the checkout's .build/ui-test-vm when none is named. It takes a check
only when every screenshot the check lists is there, from tests that passed, so one review never mixes two runs.

The hosted site has no sign-in, so a screenshot must not show the user's account or machine. Two checks hold that:

- The result must come from a virtual machine. The .xcresult records the model of the Mac it ran on.
- The text in each new screenshot is read, and none may hold this Mac's account name, full name, or host names.
  Text that the app cut short can still slip past this check, which is why the first one comes first.

A screenshot whose pixels, size, and color profile all match the kept one is left alone, so git sees no change. Each
other one is written and reported, with the count of changed pixels, the box that holds them, and a picture of the
difference in the report folder. Nothing is written when any check fails.

It needs cwebp and ImageMagick, from `brew install webp imagemagick`, and Xcode. xcresulttool writes to the system temp
folder, so a sandboxed shell has to run this without the sandbox.
"""

import argparse
import json
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

PREFIX = "review--"
KEPT_TYPES = ("webp", "png")
WORKERS = 4


def fail(message):
    sys.exit(f"collect-reviews.py: {message}")


def run(*args, cwd=None):
    return subprocess.run([str(a) for a in args], cwd=cwd, check=True, capture_output=True, text=True).stdout


def newest_result(repo):
    folder = repo / ".build/ui-test-vm"
    results = sorted(folder.glob("**/*.xcresult"), key=lambda p: p.stat().st_mtime)
    if not results:
        fail(f"no .xcresult under {folder}. Run the review tests in the VM first, with make test-app-select.")
    return results[-1]


def vm_run(result):
    """The macOS version and start time of a run, which must have been in a virtual machine."""
    summary = json.loads(run("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result))
    devices = [entry["device"] for entry in summary["devicesAndConfigurations"]]
    models = sorted({device["modelName"] for device in devices})

    if not devices or not all(model.startswith("Apple Virtual Machine") for model in models):
        fail(f"{result.name} ran on {', '.join(models) or 'an unknown Mac'}, not in a virtual machine. Its screenshots "
             "can show your account and machine names. Run the tests in the VM.")

    return devices[0]["osVersion"], summary["startTime"]


def passed_tests(result):
    tree = json.loads(run("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result))
    passed = set()

    def walk(node):
        # A test that holds a known bug in XCTExpectFailure reports "Expected Failure". Every other
        # assertion in it held, so its screenshots count as a passing test's.
        if node.get("nodeType") == "Test Case" and node.get("result") in ("Passed", "Expected Failure"):
            passed.add(node.get("nodeIdentifier"))
        for child in node.get("children", []):
            walk(child)

    for node in tree.get("testNodes", []):
        walk(node)

    return passed


def stamp(repo, macos, started, named_commit):
    """What the page says about the build. The commit is HEAD, so HEAD must be what the run tested."""
    if named_commit:
        commit = run("git", "rev-parse", "--verify", f"{named_commit}^{{commit}}", cwd=repo).strip()
    else:
        commit = run("git", "rev-parse", "HEAD", cwd=repo).strip()
        if int(run("git", "show", "-s", "--format=%ct", commit, cwd=repo)) > started:
            fail("HEAD was committed after this run began, so it is not the commit the run tested. Pass --commit <sha>.")

    branch = run("git", "rev-parse", "--abbrev-ref", "HEAD", cwd=repo).strip()
    dirty = len([line for line in run("git", "status", "--porcelain", cwd=repo).splitlines() if line.strip()])
    taken = datetime.fromtimestamp(started, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return {"commit": commit, "branch": branch, "dirtyFiles": dirty, "macos": macos, "time": taken}


def review_checks(content):
    checks = {}
    for path in (content / "checks").glob("*/check.json"):
        check = json.loads(path.read_text())
        if check.get("kind") == "review":
            checks[check["id"]] = check
    return checks


def find_shots(result, checks, exported):
    """Maps each complete review to its screenshots, as {check id: {name: (file, test)}}."""
    passed = passed_tests(result)
    run("xcrun", "xcresulttool", "export", "attachments", "--path", result, "--output-path", exported)

    found = {}
    failed = set()
    for test in json.loads((exported / "manifest.json").read_text()):
        for attachment in test.get("attachments", []):
            name = attachment["suggestedHumanReadableName"]
            if not name.startswith(PREFIX):
                continue
            # XCTest appends "_<index>_<UUID>.png" to the name it was given.
            given = name[len(PREFIX):].rsplit("_", 2)[0]
            check_id, _, shot = given.partition("--")
            if check_id not in checks:
                print(f"ignored {given}: no review check has that id", file=sys.stderr)
                continue
            if test["testIdentifier"] not in passed:
                failed.add(check_id)
                continue
            found.setdefault(check_id, {})[shot] = (exported / attachment["exportedFileName"], test["testIdentifier"])

    complete = {}
    for check_id in sorted(set(found) | failed):
        wanted = [shot["name"] for shot in checks[check_id]["screenshots"]]
        have = found.get(check_id, {})
        missing = [name for name in wanted if name not in have]
        if check_id in failed:
            print(f"skipped {check_id}: its test failed", file=sys.stderr)
        elif missing:
            print(f"skipped {check_id}: missing {', '.join(missing)}", file=sys.stderr)
        else:
            complete[check_id] = {name: have[name] for name in wanted}
    return complete


def picture(path):
    """Everything about an image that a person could see: its size, its color profile, and every pixel."""
    size = run("magick", "identify", "-format", "%wx%h", path)
    pixels = subprocess.run(["magick", str(path), "-depth", "16", "rgba:-"], check=True, capture_output=True).stdout

    # An image with no profile makes this command fail, and has none to compare.
    profile = subprocess.run(["magick", str(path), "icc:-"], capture_output=True).stdout
    return size, profile, pixels


def to_webp(source, target):
    """Writes a lossless WebP, and proves it is the same picture as its source."""
    # -exact keeps the color under fully transparent pixels, which cwebp otherwise rewrites.
    run("cwebp", "-quiet", "-lossless", "-exact", "-metadata", "icc", source, "-o", target)
    if picture(source) != picture(target):
        fail(f"the WebP made from {source} is not the same picture. Nothing was written.")


def kept_file(folder, name):
    files = [folder / f"{name}.{kind}" for kind in KEPT_TYPES if (folder / f"{name}.{kind}").exists()]
    return files[0] if files else None


def describe_change(old, new, diff):
    """Says how two pictures differ, and draws the difference when they are the same size."""
    old_size, old_profile, old_pixels = picture(old)
    new_size, new_profile, new_pixels = picture(new)

    if old_size != new_size:
        return f"size changed from {old_size} to {new_size}"
    if old_pixels == new_pixels:
        return "only the color profile changed" if old_profile != new_profile else None

    width = int(new_size.split("x")[0])
    # Eight bytes hold one pixel: four channels of 16 bits.
    changed = [i for i in range(len(new_pixels) // 8) if old_pixels[8 * i:8 * i + 8] != new_pixels[8 * i:8 * i + 8]]
    columns = [i % width for i in changed]
    left, right = min(columns), max(columns)
    top, bottom = changed[0] // width, changed[-1] // width

    diff.parent.mkdir(parents=True, exist_ok=True)
    # compare exits 1 when the pictures differ, which is the case being drawn.
    subprocess.run(["magick", "compare", str(old), str(new), str(diff)], capture_output=True)
    return f"{len(changed)} pixels, in a {right - left + 1} x {bottom - top + 1} box at {left},{top}"


def private_names():
    """The names of this Mac and its user, as a screenshot could show them."""
    names = {run("id", "-un").strip(), run("id", "-F").strip()}
    for key in ("ComputerName", "LocalHostName", "HostName"):
        # HostName is often unset, and scutil then exits 1.
        names.add(subprocess.run(["scutil", "--get", key], capture_output=True, text=True).stdout.strip())
    return sorted(name for name in names if name)


def scan_for_names(files, scratch):
    """Stops when a screenshot's text holds a private name. Files are {label: path}."""
    scanner = scratch / "read-text"
    run("swiftc", "-O", Path(__file__).resolve().parent / "read-text.swift", "-o", scanner)
    labels = {str(path): label for label, path in files.items()}
    lines = run(scanner, *labels).splitlines()

    # Spacing and punctuation are where text recognition slips most, so neither side keeps any.
    def squash(text):
        return re.sub(r"[^a-z0-9]", "", text.lower())

    names = {squash(name): name for name in private_names()}
    hits = set()
    for line in lines:
        path, _, text = line.partition("\t")
        hits |= {(labels[path], name) for squashed, name in names.items() if squashed and squashed in squash(text)}

    if hits:
        listed = "\n".join(f"  {label}: {name}" for label, name in sorted(hits))
        fail(f"these screenshots show a private name. Nothing was written.\n{listed}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("result", nargs="?", help="the .xcresult to read")
    parser.add_argument("--content", required=True, help="the content folder, a git repo")
    parser.add_argument("--repo", default=".", help="the uniterm checkout the tests ran in")
    parser.add_argument("--commit", help="the commit the run tested, when it is not HEAD")
    parser.add_argument("--report", help="where to draw the differences. A new temp folder by default")
    args = parser.parse_args()

    for tool in ("cwebp", "magick"):
        if not shutil.which(tool):
            fail(f"{tool} is missing. Run brew install webp imagemagick.")

    repo = Path(args.repo).resolve()
    content = Path(args.content).resolve()
    if run("git", "status", "--porcelain", "--", "reviews", cwd=content).strip():
        fail(f"{content}/reviews has uncommitted changes, which this could overwrite. Commit or restore them first.")

    result = Path(args.result).resolve() if args.result else newest_result(repo)
    macos, started = vm_run(result)
    build = stamp(repo, macos, started, args.commit)
    report = Path(args.report).resolve() if args.report else Path(tempfile.mkdtemp(prefix="review-differences-"))

    with tempfile.TemporaryDirectory() as folder:
        scratch = Path(folder)
        complete = find_shots(result, review_checks(content), scratch / "exported")
        shots = [(check_id, name, source) for check_id, found in complete.items() for name, (source, _) in found.items()]

        def compare(shot):
            check_id, name, source = shot
            new = scratch / "webp" / check_id / f"{name}.webp"
            new.parent.mkdir(parents=True, exist_ok=True)
            to_webp(source, new)

            old = kept_file(content / "reviews" / check_id, name)
            change = describe_change(old, new, report / check_id / f"{name}.png") if old else "new"
            return check_id, name, new, old, change

        with ThreadPoolExecutor(WORKERS) as pool:
            changes = [entry for entry in pool.map(compare, shots) if entry[4]]

        if changes:
            scan_for_names({f"{check_id}/{name}": new for check_id, name, new, _, _ in changes}, scratch)

        for check_id, name, new, old, change in changes:
            target = content / "reviews" / check_id / f"{name}.webp"
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(new, target)
            if old and old != target:
                old.unlink()

        # Every unchanged picture in the review matches this run too, so the new stamp holds for all of them.
        for check_id in sorted({entry[0] for entry in changes}):
            tests = sorted({test for _, test in complete[check_id].values()})
            manifest = {**build, "test": ", ".join(tests)}
            (content / "reviews" / check_id / "manifest.json").write_text(json.dumps(manifest, indent=1) + "\n")

    print(f"Read {len(shots)} screenshots of {len(complete)} reviews from {result.name}.")
    print(f"{len(shots) - len(changes)} match the kept ones. {len(changes)} were written:")
    for check_id, name, _, _, change in changes:
        print(f"  {check_id}/{name}: {change}")
    if any(report.glob("*/*.png")):
        print(f"Differences are drawn in {report}")


if __name__ == "__main__":
    main()
