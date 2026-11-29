#!/usr/bin/env python3
"""Copies the screenshots UI tests kept for review into the bundle's reviews/ folder.

    python3 tools/collect-reviews.py [--repo <uniterm checkout>] [<path to .xcresult>]

A UI test keeps a screenshot for review by attaching it with the name
`review--<check-id>--<screenshot-name>`. This script reads an .xcresult, the newest one under the
checkout's .build/DerivedData-test/Logs/Test when none is named, and copies each such screenshot to
reviews/<check-id>/<screenshot-name>.png. It takes a check only when every screenshot the check
lists is there, from tests that passed, so one review never mixes two runs. It writes
reviews/<check-id>/manifest.json with the commit the run came from. Run tools/build.py after it.

xcresulttool writes to the system temp folder, so a sandboxed shell has to run this without the
sandbox.
"""

import argparse
import json
import platform
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

BUNDLE = Path(__file__).resolve().parent.parent
PREFIX = "review--"


def run(*args, cwd=None):
    return subprocess.run(args, cwd=cwd, check=True, capture_output=True, text=True).stdout


def newest_result(repo):
    results = sorted((repo / ".build/DerivedData-test/Logs/Test").glob("*.xcresult"), key=lambda p: p.stat().st_mtime)
    if not results:
        sys.exit(f"collect-reviews.py: no .xcresult under {repo}/.build/DerivedData-test/Logs/Test. Run the UI tests first.")
    return results[-1]


def passed_tests(result):
    tree = json.loads(run("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(result)))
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


def stamp(repo, test):
    commit = run("git", "rev-parse", "HEAD", cwd=repo).strip()
    branch = run("git", "rev-parse", "--abbrev-ref", "HEAD", cwd=repo).strip()
    dirty = len([l for l in run("git", "status", "--porcelain", cwd=repo).splitlines() if l.strip()])
    return {
        "commit": commit, "branch": branch, "dirtyFiles": dirty,
        "macos": f"{platform.mac_ver()[0]}", "time": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "test": test,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("result", nargs="?", help="the .xcresult to read")
    parser.add_argument("--repo", default=".", help="the uniterm checkout the tests ran in")
    args = parser.parse_args()

    repo = Path(args.repo).resolve()
    result = Path(args.result).resolve() if args.result else newest_result(repo)
    checks = {}
    for path in (BUNDLE / "checks").glob("*/check.json"):
        check = json.loads(path.read_text())
        if check.get("kind") == "review":
            checks[check["id"]] = check

    passed = passed_tests(result)

    with tempfile.TemporaryDirectory() as scratch:
        run("xcrun", "xcresulttool", "export", "attachments", "--path", str(result), "--output-path", scratch)
        manifest = json.loads((Path(scratch) / "manifest.json").read_text())

        found = {}
        unknown = []
        failed = set()
        for test in manifest:
            for attachment in test.get("attachments", []):
                name = attachment["suggestedHumanReadableName"]
                if not name.startswith(PREFIX):
                    continue
                # XCTest appends "_<index>_<UUID>.png" to the name it was given.
                given = name[len(PREFIX):].rsplit("_", 2)[0]
                check_id, _, shot = given.partition("--")
                if check_id not in checks:
                    unknown.append(given)
                    continue
                if test["testIdentifier"] not in passed:
                    failed.add(check_id)
                    continue
                found.setdefault(check_id, {})[shot] = (Path(scratch) / attachment["exportedFileName"], test["testIdentifier"])

        taken = []
        for check_id, check in sorted(checks.items()):
            wanted = [s["name"] for s in check["screenshots"]]
            have = found.get(check_id, {})
            if not have:
                continue
            missing = [w for w in wanted if w not in have]
            if missing or check_id in failed:
                why = "its test failed" if check_id in failed else "missing " + ", ".join(missing)
                print(f"skipped {check_id}: {why}", file=sys.stderr)
                continue

            folder = BUNDLE / "reviews" / check_id
            folder.mkdir(parents=True, exist_ok=True)
            for old in folder.glob("*.png"):
                old.unlink()
            for shot in wanted:
                shutil.copyfile(have[shot][0], folder / f"{shot}.png")
            tests = sorted({have[s][1] for s in wanted})
            (folder / "manifest.json").write_text(json.dumps(stamp(repo, ", ".join(tests)), indent=1) + "\n")
            taken.append(check_id)

    for name in unknown:
        print(f"ignored {name}: no review check has that id", file=sys.stderr)

    print(f"Collected {len(taken)} reviews from {result.name}.")
    for check_id in taken:
        print(f"  {check_id}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
