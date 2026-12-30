#!/usr/bin/env python3
"""Report how often a pull request's CI run fails on its first attempt, and what failed.

It reads GitHub's records of the `ci` workflow's pull request runs created inside a window. Answers are
kept under .build and read once. A finished run's jobs and logs never change. A pull request does, so
the answers about pull requests are named by the window's end, and only a report with the same end
reads them again. GitHub stops serving old job logs, so a window measured late names fewer failing
tests than one measured at the time.

Only full runs count. CI marks each test job of a run that chose a subset of the tests, and those runs
are counted apart and left out of the figures.

The unit is a run, which is one push to a pull request. Its first try is attempt 1. A rerun of the
same commit is a later attempt of the same run. A failure fixed by a new push is a new run.
"""

import argparse
import collections
import glob
import json
import os
import re
import statistics
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PACKAGE = os.path.join(ROOT, "Packages", "UnitermKit")

# A change to one of these can change any test's result, so it reaches every test target.
BUILD_WIDE = ("Makefile", "scripts/", ".github/", "ghostty.pin", "ThirdParty/", ".swift-format")

FAILED = ("failure", "timed_out")

# A pull request's code decides what its job logs hold, so a log can carry terminal control sequences.
# Everything from a log or from GitHub that the report prints passes through plain() first.
CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")

FAILED_TEST = re.compile(r"Test Case '-\[(\S+) (\S+)\]' failed|error: -\[(\S+) (\S+)\]")
TIMED_TEST = re.compile(r"Test Case '-\[(\S+) \S+\]' (?:passed|failed) \((\d+\.\d+) seconds\)")


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    parser.add_argument("--since", required=True, help="start of the window, as 2026-12-01T00:00:00Z")
    parser.add_argument("--until", default=now, help="end of the window, as 2026-12-05T19:08:00Z. Defaults to now")
    parser.add_argument("--repo", default="space-armada/uniterm")
    parser.add_argument("--cache", default=os.path.join(ROOT, ".build", "ci-first-try-report"))
    parser.add_argument("--gh", default="gh")
    return parser.parse_args()


class GitHub:
    def __init__(self, args):
        self.gh = args.gh
        self.repo = args.repo
        self.cache = args.cache
        self.escapes_flag = self.knows_escapes_flag()
        os.makedirs(self.cache, exist_ok=True)

    def knows_escapes_flag(self):
        """Whether this gh has --allow-escape-sequences, which gh 2.108 needs to print a CI log.

        An older gh fails when it is passed the flag, and a gh whose help fails counts as one that
        does not know it.
        """
        try:
            out = subprocess.run([self.gh, "api", "--help"], capture_output=True)
        except OSError:
            return False
        return out.returncode == 0 and b"--allow-escape-sequences" in out.stdout + out.stderr

    def call(self, path, log=False):
        """Only a log read takes the escape flag, after the path."""
        command = [self.gh, "api", f"repos/{self.repo}/{path}"]
        if log and self.escapes_flag:
            command.append("--allow-escape-sequences")
        return subprocess.run(command, capture_output=True)

    def json(self, path, cache_name=None):
        file = os.path.join(self.cache, cache_name) if cache_name else None
        if file and os.path.exists(file):
            return json.load(open(file))

        out = self.call(path)
        if out.returncode != 0:
            sys.exit(f"Could not read {path} from GitHub: {plain(out.stderr.decode(errors='replace')[:200])}")

        value = json.loads(out.stdout)
        if file:
            json.dump(value, open(file, "w"))
        return value

    def log(self, job):
        """A job's log, or None when GitHub no longer serves it."""
        file = os.path.join(self.cache, f"log-{job}.txt")
        if not os.path.exists(file):
            out = self.call(f"actions/jobs/{job}/logs", log=True)
            if out.returncode != 0:
                return None
            open(file, "wb").write(out.stdout)
        return plain(open(file, errors="replace").read())


def plain(text):
    """The text with each control character, an escape among them, replaced by a question mark."""
    return CONTROL.sub("?", str(text).replace("\r\n", "\n"))


def moment(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def summary(values):
    if not values:
        return "none"
    ordered = sorted(values)
    p90 = ordered[min(len(ordered) - 1, int(0.9 * len(ordered)))]
    return f"median {statistics.median(ordered):.1f}, p90 {p90:.1f}, n={len(ordered)}"


def list_runs(github, since, until):
    runs = []
    page = 1
    while True:
        # The window is never cached, because a run inside it may still have been in progress.
        found = github.json(
            f"actions/runs?event=pull_request&status=completed&created={since}..{until}&per_page=100&page={page}"
        )["workflow_runs"]
        if not found:
            break
        runs += [run for run in found if run["name"] == "ci"]
        page += 1
    return sorted(runs, key=lambda run: run["created_at"])


def list_pulls(github, until):
    """Every pull request of the repository, merged or not.

    The oldest come first, so one opened between two page reads cannot move another onto a page
    already saved.
    """
    pulls = []
    page = 1
    while True:
        found = github.json(
            f"pulls?state=all&sort=created&direction=asc&per_page=100&page={page}", f"pulls-{until}-{page}.json"
        )
        pulls += found
        if len(found) < 100:
            return pulls
        page += 1


def pulls_of_run(run, pulls):
    """The numbers of the pull requests a run was for.

    A run's head commit may be an older head of its pull request, and GitHub names no pull request
    for the commit of one that is open or closed unmerged, so the head repository and branch decide.
    Branch names are reused, so the pull request must also have been open when the run was created.
    """
    # GitHub gives no head repository once a fork is deleted.
    repository = run["head_repository"]
    if not repository:
        return []

    created = moment(run["created_at"])
    return [
        pull["number"]
        for pull in pulls
        if pull["head"]["repo"]
        and pull["head"]["repo"]["full_name"] == repository["full_name"]
        and pull["head"]["ref"] == run["head_branch"]
        and moment(pull["created_at"]) <= created
        and (not pull["closed_at"] or created <= moment(pull["closed_at"]))
    ]


def fresh_jobs(github, run):
    """The jobs each attempt ran itself, one list per attempt.

    A rerun of the failed jobs lists the jobs it carried over again, with a new id and the attempt's
    own number. Only their name and times stay the same, so those identify them.
    """
    seen = set()
    attempts = []
    for attempt in range(1, run["run_attempt"] + 1):
        listed = github.json(
            f"actions/runs/{run['id']}/attempts/{attempt}/jobs?per_page=100", f"jobs-{run['id']}-{attempt}.json"
        )["jobs"]

        fresh = []
        for job in listed:
            key = (job["name"], job["started_at"], job["completed_at"])
            if key in seen or job["conclusion"] == "skipped" or not job["completed_at"]:
                continue
            seen.add(key)

            job["minutes"] = (moment(job["completed_at"]) - moment(job["started_at"])).total_seconds() / 60
            job["macos"] = any("macos" in label for label in job["labels"])
            fresh.append(job)
        attempts.append(fresh)
    return attempts


def wall_minutes(jobs):
    if not jobs:
        return 0
    start = min(moment(job["started_at"]) for job in jobs)
    end = max(moment(job["completed_at"]) for job in jobs)
    return (end - start).total_seconds() / 60


def short(name):
    return name.split(".")[-1]


def failing_tests(log):
    tests = set()
    for match in FAILED_TEST.finditer(log):
        tests.add(f"{short(match.group(1) or match.group(3))}/{match.group(2) or match.group(4)}")
    return tests


def package_targets():
    """Each target of the package manifest: its kind, the targets it names, and its folder."""
    source = open(os.path.join(PACKAGE, "Package.swift")).read()
    targets = {}

    def closing(text, start, opener, closer):
        depth, at = 1, start
        while depth:
            depth += {opener: 1, closer: -1}.get(text[at], 0)
            at += 1
        return at - 1

    for match in re.finditer(r"\.(target|testTarget|executableTarget|binaryTarget)\(", source):
        body = source[match.end() : closing(source, match.end(), "(", ")")]
        name = re.search(r'name:\s*"([^"]+)"', body).group(1)

        names = []
        listed = re.search(r"dependencies:\s*\[", body)
        if listed:
            inner = body[listed.end() : closing(body, listed.end(), "[", "]")]
            names = re.findall(r'"([^"]+)"', re.sub(r"\.product\([^)]*\)", "", inner))

        kind = match.group(1)
        path = re.search(r'path:\s*(?:"([^"]+)"|(\w+))', body)
        if path and path.group(2):
            # A path the manifest holds in a constant, such as a binary target's.
            path = re.search(rf'\blet {path.group(2)}\s*=\s*"([^"]+)"', source)
        folder = path.group(1) if path else ("Tests/" if kind == "testTarget" else "Sources/") + name
        targets[name] = (kind, names, folder)
    return targets


def reach_of(targets, name):
    seen = {name}
    stack = [name]
    while stack:
        for dependency in targets[stack.pop()][1]:
            if dependency in targets and dependency not in seen:
                seen.add(dependency)
                stack.append(dependency)
    return seen


def test_classes(targets):
    classes = {}
    for name, (kind, _, folder) in targets.items():
        if kind != "testTarget":
            continue
        for file in glob.glob(os.path.join(PACKAGE, folder, "**", "*.swift"), recursive=True):
            for found in re.findall(r"class\s+(\w+)\s*:\s*\w*TestCase", open(file, errors="replace").read()):
                classes[found] = name
    return classes


def main():
    args = parse_args()
    github = GitHub(args)

    runs = list_runs(github, args.since, args.until)
    with ThreadPoolExecutor(6) as pool:
        attempts_of = dict(zip((run["id"] for run in runs), pool.map(lambda run: fresh_jobs(github, run), runs)))

    # A run that only changed documents skips the test jobs, so it says nothing about a first try.
    runs = [run for run in runs if any(job["name"].startswith("app") for job in attempts_of[run["id"]][0])]
    subsets = [run for run in runs if any("subset" in job["name"] for job in attempts_of[run["id"]][0])]
    runs = [run for run in runs if run not in subsets]
    if not runs:
        sys.exit("No pull request run in the window ran the full test jobs.")

    def first_failed(run):
        return any(job["conclusion"] in FAILED for job in attempts_of[run["id"]][0])

    green = [run for run in runs if run["conclusion"] == "success"]
    clean = [run for run in green if run["run_attempt"] == 1]
    rerun_green = [run for run in green if run["run_attempt"] > 1]
    failed_first = [run for run in runs if first_failed(run)]

    print(f"Window: {args.since} to {args.until}")
    print(f"Pull request runs that ran the test jobs: {len(runs)}")
    if subsets:
        print(f"  left out, since they ran a subset of the tests: {len(subsets)}")
    print(f"  ended: {dict(collections.Counter(plain(run['conclusion']) for run in runs))}")
    print(f"  first try failed: {len(failed_first)} of {len(runs)} ({len(failed_first) / len(runs):.0%})")
    print(f"  failed, then passed on a rerun of the same commit: {len(rerun_green)} ({len(rerun_green) / len(runs):.0%})")
    print(f"  attempts of the runs that ended green: {sorted(collections.Counter(run['run_attempt'] for run in green).items())}")

    print("\nMinutes:")
    print(f"  wall time of a run that passed first try: {summary([wall_minutes(attempts_of[run['id']][0]) for run in clean])}")
    macos = [sum(job["minutes"] for job in attempts_of[run["id"]][0] if job["macos"]) for run in clean]
    print(f"  macOS runner minutes of a run that passed first try: {summary(macos)}")
    for prefix in ("package", "app"):
        passed = [
            job["minutes"]
            for run in runs
            for attempt in attempts_of[run["id"]]
            for job in attempt
            if job["name"].startswith(prefix) and job["conclusion"] == "success"
        ]
        print(f"  a passing `{prefix}` job: {summary(passed)}")

    reruns = [attempt for run in runs for attempt in attempts_of[run["id"]][1:] if attempt]
    print(f"  wall time of one rerun: {summary([wall_minutes(attempt) for attempt in reruns])}")
    print(f"  macOS runner minutes of one rerun: {summary([sum(job['minutes'] for job in attempt if job['macos']) for attempt in reruns])}")
    to_green = [wall_minutes([job for attempt in attempts_of[run["id"]] for job in attempt]) for run in rerun_green]
    print(f"  first start to green, for a run that needed a rerun: {summary(to_green)}")

    every = [job for run in runs for attempt in attempts_of[run["id"]] for job in attempt if job["macos"]]
    total = sum(job["minutes"] for job in every)
    in_reruns = sum(job["minutes"] for attempt in reruns for job in attempt if job["macos"])
    in_failed = sum(job["minutes"] for job in every if job["conclusion"] in FAILED)
    print(f"  macOS runner minutes: {total:.0f}, {in_reruns / total:.0%} in reruns, {in_failed / total:.0%} in jobs that failed")

    # Which tests failed, and on how many branches.
    failed_jobs = [
        (run, job)
        for run in runs
        for attempt in attempts_of[run["id"]]
        for job in attempt
        if job["conclusion"] in FAILED and job["name"] != "ci"
    ]
    with ThreadPoolExecutor(6) as pool:
        logs = list(pool.map(lambda pair: github.log(pair[1]["id"]), failed_jobs))

    jobs_of = collections.Counter()
    branches_of = collections.defaultdict(set)
    tests_of_run = collections.defaultdict(set)
    unnamed_runs = set()
    unread = 0
    package_logs = []

    for (run, job), log in zip(failed_jobs, logs):
        if log is None:
            unread += 1
            unnamed_runs.add(run["id"])
            continue
        if job["name"].startswith("package"):
            package_logs.append(log)

        tests = failing_tests(log)
        if not tests:
            unnamed_runs.add(run["id"])
        for test in tests:
            jobs_of[test] += 1
            branches_of[test].add(run["head_branch"])
            tests_of_run[run["id"]].add(test)

    print(f"\nFailed jobs: {len(failed_jobs)}, of which {unread} have a log GitHub no longer serves")
    print(f"Distinct failing tests: {len(jobs_of)}")
    print("Tests that failed on two or more branches, as failed jobs and branches:")
    for test, count in jobs_of.most_common():
        if len(branches_of[test]) >= 2:
            print(f"  {count:3} {len(branches_of[test]):3}  {test}")

    # A failed first try is a proven flake when the same commit later passed. It is a likely flake
    # when every test it failed also failed on another branch. The rest failed a test only their own
    # branch failed, or a job that named no test.
    proven = likely = own = 0
    for run in failed_first:
        tests = tests_of_run[run["id"]]
        if run["conclusion"] == "success":
            proven += 1
        elif tests and run["id"] not in unnamed_runs and all(len(branches_of[test]) >= 2 for test in tests):
            likely += 1
        else:
            own += 1
    print(f"\nThe {len(failed_first)} failed first tries:")
    print(f"  proven flake, the same commit passed on a rerun: {proven}")
    print(f"  likely flake, every failing test also failed on another branch: {likely}")
    print(f"  the branch's own failure, or a job that named no test: {own}")

    # What a run of only the reachable package test targets would have skipped.
    targets = package_targets()
    test_targets = [name for name, (kind, _, _) in targets.items() if kind == "testTarget"]
    reach = {name: reach_of(targets, name) for name in test_targets}
    classes = test_classes(targets)

    seconds_by_log = collections.defaultdict(list)
    for log in package_logs:
        seconds = collections.Counter()
        for match in TIMED_TEST.finditer(log):
            seconds[classes.get(short(match.group(1)))] += float(match.group(2))
        # A job that stopped early would understate every target.
        if sum(seconds.values()) > 900:
            for name, value in seconds.items():
                seconds_by_log[name].append(value)
    seconds_of = {name: statistics.median(values) for name, values in seconds_by_log.items() if name}
    all_seconds = sum(seconds_of.get(name, 0) for name in test_targets)

    failures_by_target = collections.Counter()
    for (run, job), log in zip(failed_jobs, logs):
        if log is not None and job["name"].startswith("package"):
            for test in failing_tests(log):
                failures_by_target[classes.get(test.split("/")[0], "unknown")] += 1

    listed = list_pulls(github, args.until)
    matches = [pulls_of_run(run, listed) for run in runs]
    unmatched = sum(1 for numbers in matches if not numbers)
    pulls = {}
    for number in sorted({number for numbers in matches for number in numbers}):
        pulls[number] = []
        page = 1
        while True:
            files = github.json(
                f"pulls/{number}/files?per_page=100&page={page}", f"files-of-{number}-{args.until}-{page}.json"
            )
            pulls[number] += [file["filename"] for file in files]
            if len(files) < 100:
                break
            page += 1

    selected = {}
    build_wide = 0
    for number, files in pulls.items():
        changed = set()
        everything = False
        for file in files:
            if file.startswith("Packages/UnitermKit/"):
                inside = file[len("Packages/UnitermKit/") :]
                owners = [name for name, (_, _, folder) in targets.items() if inside.startswith(folder + "/")]
                if owners:
                    changed.add(max(owners, key=lambda name: len(targets[name][2])))
                else:
                    everything = True
            elif file.startswith(BUILD_WIDE):
                everything = True

        build_wide += everything
        selected[number] = set(test_targets) if everything else {name for name in test_targets if reach[name] & changed}

    print(f"\nPackage test selection by the target graph, over {len(pulls)} pull requests:")
    print(f"  pull request runs that match no pull request: {unmatched}")
    print(f"  median package test seconds on CI, from {len(next(iter(seconds_by_log.values()), []))} logs: {all_seconds:.0f}")
    if all_seconds:
        skipped = [1 - sum(seconds_of.get(name, 0) for name in chosen) / all_seconds for chosen in selected.values()]
        print(f"  share of those seconds a pull request would skip: median {statistics.median(skipped):.0%}")
    print(f"  pull requests that change a build-wide file, and so run everything: {build_wide}")
    print("  slowest test targets, with their seconds, their failed tests, and the pull requests that still run them:")
    for name in sorted(test_targets, key=lambda name: -seconds_of.get(name, 0))[:8]:
        still = sum(1 for chosen in selected.values() if name in chosen)
        print(f"    {name:28} {seconds_of.get(name, 0):5.0f} s  {failures_by_target[name]:3} failed  {still} of {len(pulls)}")


if __name__ == "__main__":
    main()
