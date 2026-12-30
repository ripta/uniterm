#!/usr/bin/env python3
"""Prints how long each UI test class took in one CI run, for scripts/ui-test-class-times.txt.

    scripts/ui-test-class-times.py RUN_ID [--repo OWNER/NAME]

It reads the latest attempt of each app shard job in the run with gh, and takes each class's time
from XCTest's "Test Suite 'Class' passed at" line and the "Executed" line after it. It refuses a run
whose app jobs did not all pass, since a failed or cut-off shard under-reports its classes, and a run
of a subset, which names only the classes a change reached.
"""

import argparse
import json
import re
import subprocess
import sys

SUITE = re.compile(r"Test Suite '([A-Za-z0-9_]+)' (?:passed|failed) at")
EXECUTED = re.compile(r"Executed \d+ tests?.* in ([0-9.]+) \(")


def gh(*args):
    return subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("run", help="the CI run id")
    parser.add_argument("--repo", default="space-armada/uniterm")
    options = parser.parse_args()

    jobs = json.loads(
        gh("api", f"repos/{options.repo}/actions/runs/{options.run}/jobs?filter=latest&per_page=100")
    )["jobs"]
    # The nightly run calls the ci workflow, so its jobs are named "full / app (0)". A skipped job
    # ran nothing.
    shards = [
        job for job in jobs if job["name"].split(" / ")[-1].startswith("app") and job["conclusion"] != "skipped"
    ]

    if not shards:
        sys.exit(f"error: run {options.run} has no app jobs")

    # The CI plan marks every test job of a run that is not a full one.
    if any("subset" in job["name"] for job in jobs):
        sys.exit(f"error: run {options.run} ran a subset of the tests, so it does not time every class")

    unfinished = [job["name"] for job in shards if job["conclusion"] != "success"]
    if unfinished:
        sys.exit(f"error: run {options.run} has app jobs that did not pass: {', '.join(unfinished)}")

    seconds = {}
    for job in shards:
        lines = gh("run", "view", options.run, "--repo", options.repo, "--log", "--job", str(job["id"])).splitlines()
        for index, line in enumerate(lines[:-1]):
            suite = SUITE.search(line)
            executed = EXECUTED.search(lines[index + 1])
            if suite and executed:
                seconds[suite.group(1)] = float(executed.group(1))

    if not seconds:
        sys.exit(f"error: found no class times in run {options.run}")

    print("# Seconds each UI test class took in CI, which scripts/shard-ui-tests.sh balances the shards by.")
    print(f"# Taken from run {options.run}, whose app shards all passed.")
    print("# Refresh it from a later clean run with: make ui-test-times RUN=<run id>")
    for name in sorted(seconds):
        print(f"{name} {seconds[name]}")


if __name__ == "__main__":
    main()
