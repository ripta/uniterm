#!/usr/bin/env python3
"""Prints how long each package test target took in one CI run, for scripts/package-test-times.txt.

    scripts/package-test-times.py RUN_ID [--repo OWNER/NAME]

It reads the latest attempt of the run's two package jobs with gh, and adds up XCTest's "Test Case"
lines by module, which is the test target. It refuses a run of a subset, which leaves targets out, and
a run whose two package jobs did not both pass, since a failed or cut-off job under-reports its
targets. A test target the run did not time is named on stderr. The plan still gives it a job.
"""

import argparse
import collections
import importlib.util
import json
import os
import re
import subprocess
import sys

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
CASE = re.compile(r"Test Case '-\[(\w+)\.\w+ \w+\]' (?:passed|failed|skipped) \(([0-9.]+) seconds\)")


def gh(*args):
    return subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout


def test_targets():
    spec = importlib.util.spec_from_file_location("ci_select", os.path.join(SCRIPTS, "ci-select.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.Layout(os.path.dirname(SCRIPTS)).tests


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("run", help="the CI run id")
    parser.add_argument("--repo", default="space-armada/uniterm")
    options = parser.parse_args()

    jobs = json.loads(
        gh("api", f"repos/{options.repo}/actions/runs/{options.run}/jobs?filter=latest&per_page=100")
    )["jobs"]

    # The CI plan marks every test job of a run that is not a full one.
    if any("subset" in job["name"] for job in jobs):
        sys.exit(f"error: run {options.run} ran a subset of the tests, so it does not time every target")

    # The nightly run calls the ci workflow, so its jobs are named "full / package (0)".
    named = {job["name"].split(" / ")[-1]: job for job in jobs}
    halves = []
    for name in ("package (0)", "package (1)"):
        if name not in named:
            sys.exit(f"error: run {options.run} lacks the job {name}")
        if named[name]["conclusion"] != "success":
            sys.exit(f"error: run {options.run} has a package job that did not pass: {name}")
        halves.append(named[name])

    seconds = collections.defaultdict(float)
    for job in halves:
        log = gh("run", "view", options.run, "--repo", options.repo, "--log", "--job", str(job["id"]))
        for match in CASE.finditer(log):
            seconds[match.group(1)] += float(match.group(2))

    if not seconds:
        sys.exit(f"error: found no test times in run {options.run}")

    targets = test_targets()
    for name in targets:
        if name not in seconds:
            print(f"warning: run {options.run} has no time for {name}", file=sys.stderr)

    print("# Seconds each package test target's tests took in CI, which scripts/ci-select.py splits the")
    print("# package jobs by.")
    print(f"# Taken from run {options.run}, whose two package jobs passed.")
    print("# Refresh it from a later full run with: make package-test-times RUN=<run id>")
    for name in sorted(seconds):
        print(f"{name} {round(seconds[name], 1)}")


if __name__ == "__main__":
    main()
