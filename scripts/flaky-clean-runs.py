#!/usr/bin/env python3
"""Counts the clean CI runs of each flaky-test entry that carries a Count line.

    flaky-clean-runs.py --gh GH --repo OWNER/NAME --cache DIR --flaky spec/flaky-tests.md

An entry under "Potential" in spec/flaky-tests.md opts in with one line:

    - Count: `ListConverterJobTests.testAHelperPastTheFootprintCapIsEnded` since "Stop the list converter
      footprint tests' clock so only the footprint decides", N 4.

The line names each of the entry's tests by class and method, the subject of the latest fix on main, and N. The
entry moves to Fixed after about 3N consecutive clean runs. The rules are in "Rule" in spec/flaky-tests.md.

A run attempt counts only when its head descends from the fix on main. A pull request's runs from before the fix
landed hold a copy of the fix with another SHA, so they are left out. That can only undercount.

Each attempt of the CI and nightly workflows is judged from the logs of the jobs that ran the entry's tests: the
package jobs for package tests, and the app shards for UI tests. A job a rerun carried from an earlier attempt
counts only in the attempt that ran it. Attempts are ordered by when their last job finished.

- Clean: every one of the entry's tests started and passed.
- Neutral: none started, or only some started and each one passed. It neither counts nor breaks the streak.
- Broken: a test failed, or started and never finished. The streak starts over.

A failure may belong to another entry, which the rule says neither counts nor breaks the streak. The script cannot
tell, so it breaks the streak and lists the failure for a person to read. A job whose log GitHub no longer serves is
listed apart too, and the attempt is judged without it.

Finished jobs, logs, and comparisons never change, so each is cached under the cache folder and fetched once.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

COUNT_LINE = re.compile(r'^- Count: (?P<tests>(?:`[^`]+`(?:, | and )?)+) since "(?P<subject>[^"]+)", N (?P<n>\d+)\.')
TEST_NAME = re.compile(r"`([A-Za-z_][\w]*)\.([A-Za-z_]\w*)`")


class Failure(Exception):
    pass


@dataclass
class Entry:
    title: str
    tests: list[tuple[str, str]]
    subject: str
    n: int
    fix: str = ""
    fix_date: str = ""
    streak: int = 0
    broken: list[str] = field(default_factory=list)
    unread: list[str] = field(default_factory=list)


class GitHub:
    def __init__(self, gh: str, repo: str, cache: Path):
        self.gh, self.repo, self.cache = gh, repo, cache
        self.escapes_flag = self.knows_escapes_flag()
        cache.mkdir(parents=True, exist_ok=True)

    def knows_escapes_flag(self) -> bool:
        """Whether this gh has --allow-escape-sequences, which gh 2.108 needs to print a CI log.

        An older gh fails when it is passed the flag, and a gh whose help fails counts as one that
        does not know it.
        """
        try:
            result = subprocess.run([self.gh, "api", "--help"], capture_output=True)
        except OSError:
            return False

        return result.returncode == 0 and b"--allow-escape-sequences" in result.stdout + result.stderr

    def raw(self, path: str, log: bool = False) -> bytes | None:
        """The answer for a path. Only a log read takes the escape flag, after the path."""
        command = [self.gh, "api", path]

        if log and self.escapes_flag:
            command.append("--allow-escape-sequences")

        result = subprocess.run(command, capture_output=True)

        return result.stdout if result.returncode == 0 else None

    def json(self, path: str):
        data = self.raw(path)

        if data is None:
            raise Failure(f"GitHub did not answer {path}.")

        return json.loads(data)

    def cached(self, key: str, fetch, keep) -> object:
        """Returns a cached answer, or fetches one and caches it when `keep` says it is final."""
        file = self.cache / (hashlib.sha256(key.encode()).hexdigest() + ".json")

        if file.exists():
            return json.loads(file.read_text())

        value = fetch()

        if keep(value):
            file.write_text(json.dumps(value))

        return value


def parse_entries(text: str) -> list[Entry]:
    entries, title, in_potential = [], None, False
    lines = text.splitlines()

    for index, line in enumerate(lines):
        if line.startswith("## "):
            in_potential = line.strip() == "## Potential"
            continue

        if line.startswith("### "):
            title = line[4:].strip()
            continue

        if not in_potential or title is None or not line.startswith("- Count:"):
            continue

        joined = line
        for follow in lines[index + 1 :]:
            if not follow.startswith("  ") or follow.lstrip().startswith("- "):
                break
            joined += " " + follow.strip()

        match = COUNT_LINE.match(joined)

        if not match:
            raise Failure(f'The Count line of "{title}" does not read as: - Count: `Class.test` since "subject", N 4.')

        tests = TEST_NAME.findall(match["tests"])
        entries.append(Entry(title, tests, match["subject"], int(match["n"])))

    return entries


def find_fixes(github: GitHub, entries: list[Entry]) -> None:
    wanted = {entry.subject for entry in entries}
    found: dict[str, list[tuple[str, str]]] = {subject: [] for subject in wanted}
    page = 1

    while True:
        commits = github.json(f"repos/{github.repo}/commits?sha=main&per_page=100&page={page}")

        for commit in commits:
            subject = commit["commit"]["message"].split("\n", 1)[0]
            if subject in found:
                found[subject].append((commit["sha"], commit["commit"]["committer"]["date"]))

        if len(commits) < 100:
            break

        page += 1

    for entry in entries:
        matches = found[entry.subject]

        # A branch ahead of main can hold a Count line before its fix lands. That entry waits.
        if not matches:
            continue

        if len(matches) > 1:
            raise Failure(
                f'"{entry.title}" names the fix "{entry.subject}", which matches {len(matches)} commits on main.'
            )

        entry.fix, entry.fix_date = matches[0]


def holds(github: GitHub, fix: str, head: str) -> bool:
    status = github.cached(
        f"compare {fix} {head}",
        lambda: github.json(f"repos/{github.repo}/compare/{fix}...{head}")["status"],
        lambda value: True,
    )

    return status in ("ahead", "identical")


def attempt_jobs(github: GitHub, run: int, attempt: int) -> list[dict]:
    return github.cached(
        f"jobs {run} {attempt}",
        lambda: github.json(f"repos/{github.repo}/actions/runs/{run}/attempts/{attempt}/jobs?per_page=100")["jobs"],
        lambda jobs: all(job.get("status", "completed") == "completed" for job in jobs),
    )


def job_log(github: GitHub, job: int) -> str | None:
    file = github.cache / f"log-{job}.txt"

    if file.exists():
        return file.read_text(errors="replace")

    data = github.raw(f"repos/{github.repo}/actions/jobs/{job}/logs", log=True)

    if data is None:
        return None

    file.write_bytes(data)

    return data.decode(errors="replace")


def outcomes(log: str, tests: list[tuple[str, str]]) -> dict[tuple[str, str], str]:
    """Each test's last word in the log: started, passed, or failed. A test the log never names is absent."""
    result = {}

    for cls, method in tests:
        pattern = re.compile(r"Test Case '-\[(?:[\w]+\.)?" + re.escape(cls) + " " + re.escape(method) + r"\]' (started|passed|failed)")

        for match in pattern.finditer(log):
            result[(cls, method)] = match[1]

    return result


def wants(job: dict, tests: list[tuple[str, str]]) -> bool:
    ui = any(cls.endswith("UITests") for cls, _ in tests)
    package = any(not cls.endswith("UITests") for cls, _ in tests)

    # A shared job runs package tests in an app job, and its name says so.
    runs_package = job["name"].split(" / ")[-1].startswith("package") or ", package" in job["name"]

    return (package and runs_package) or (ui and job["name"].split(" / ")[-1].startswith("app"))


def count(github: GitHub, entries: list[Entry]) -> None:
    entries = [entry for entry in entries if entry.fix]

    if not entries:
        return

    since = min(entry.fix_date for entry in entries)[:10]
    runs = []

    # The nightly run is a CI attempt too. It has no list until the workflow is on main.
    for workflow in ("ci.yml", "nightly.yml"):
        page = 1

        while True:
            data = github.raw(
                f"repos/{github.repo}/actions/workflows/{workflow}/runs?created=>={since}&per_page=100&page={page}"
            )

            if data is None:
                if workflow == "ci.yml":
                    raise Failure(f"GitHub did not list the runs of {workflow}.")
                break

            listed = json.loads(data)["workflow_runs"]
            runs += listed

            if len(listed) < 100:
                break

            page += 1

    attempts = []

    for run in runs:
        for attempt in range(1, run["run_attempt"] + 1):
            jobs = [job for job in attempt_jobs(github, run["id"], attempt) if job.get("run_attempt", attempt) == attempt]
            finished = [job["completed_at"] for job in jobs if job.get("completed_at")]

            if finished:
                attempts.append((max(finished), run, attempt, jobs))

    attempts.sort(key=lambda item: item[0])

    for entry in entries:
        for _, run, attempt, jobs in attempts:
            if run["created_at"] < entry.fix_date or not holds(github, entry.fix, run["head_sha"]):
                continue

            where = f"run {run['id']} attempt {attempt}"
            seen: dict[tuple[str, str], str] = {}

            for job in jobs:
                if not wants(job, entry.tests) or job.get("conclusion") in (None, "skipped"):
                    continue

                log = job_log(github, job["id"])

                if log is None:
                    entry.unread.append(f"{where}, {job['name']}")
                    continue

                seen.update(outcomes(log, entry.tests))

            if not seen:
                continue

            if any(word == "failed" for word in seen.values()):
                entry.streak = 0
                entry.broken.append(f"{where}: a test failed")
            elif any(word == "started" for word in seen.values()):
                entry.streak = 0
                entry.broken.append(f"{where}: a test started and never finished")
            elif len(seen) == len(entry.tests):
                entry.streak += 1


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--gh", default="gh")
    parser.add_argument("--repo", required=True)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--flaky", required=True, type=Path)
    args = parser.parse_args()

    try:
        entries = parse_entries(args.flaky.read_text())

        print("Clean CI runs of the flaky-test entries with a Count line:")

        if not entries:
            print("  WAITING: no entry has a Count line.")
            return 0

        github = GitHub(args.gh, args.repo, args.cache)
        find_fixes(github, entries)
        count(github, entries)
    except Failure as failure:
        print(failure, file=sys.stderr)
        return 1

    for entry in entries:
        if not entry.fix:
            print(f'  WAITING: its fix "{entry.subject}" is not on main yet: {entry.title}')
            continue

        target = 3 * entry.n
        state = "FIRED" if entry.streak >= target else "WAITING"
        print(f"  {state}: {entry.streak} of {target} consecutive clean runs: {entry.title}")

        for line in entry.broken:
            print(f"    broke the streak, read whether it belongs to this entry: {line}")

        for line in entry.unread:
            print(f"    log GitHub would not serve: {line}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
