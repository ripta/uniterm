#!/usr/bin/env python3
"""The nightly full run's record: whether to run, what failed, and what a pull request is warned of.

    ci-nightly.py decide    skip a commit of main that already passed in full
    ci-nightly.py report    once a run's reruns stop, open, update, or close the one issue for failures
    ci-nightly.py warn      warn a pull request while the issue is open or a full pass is overdue

A full pass is a successful `full-pass` check run on a commit that a nightly run of this repository
passed. The nightly workflow writes that check run, and a run of a subset never does. A fork's pull
request can add a job of the same name, so the check run alone says nothing.

Each reads GitHub from GITHUB_REPOSITORY with gh. See .github/workflows/nightly.yml.
"""

import importlib.util
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone

SCRIPTS = os.path.dirname(os.path.abspath(__file__))

TITLE = "The nightly full run of main failed"
STATE_MARK = "<!-- nightly-state "
STATE = re.compile(STATE_MARK + r"(.*?) -->", re.DOTALL)
# The nightly run is daily, so a full pass older than this is overdue.
OVERDUE_HOURS = 36
GATHERING = ("ci", "full / ci", "full-pass")
WORKFLOW = ".github/workflows/nightly.yml"
# Only these events start the nightly run.
TRUSTED_EVENTS = ("schedule", "workflow_dispatch")
NEVER_RAN = "Jobs that never ran"
# GitHub hands over a range of commits in pages of at most 100. A range longer than these pages is
# reported as cut.
COMPARE_PAGES = 20
# With no full pass to start from, the report looks this far back on main, and names this many merges.
HISTORY_PAGES = 3
HISTORY_MERGES = 30


class GitHubError(Exception):
    pass


class GitHub:
    def __init__(self):
        self.gh = os.environ.get("CI_NIGHTLY_GH", "gh")
        self.repo = os.environ.get("GITHUB_REPOSITORY", "")
        if not re.fullmatch(r"[^/\s]+/[^/\s]+", self.repo):
            raise GitHubError("GITHUB_REPOSITORY must name a repository.")

    def call(self, path, *arguments):
        out = subprocess.run([self.gh, "api", f"repos/{self.repo}/{path}", *arguments], capture_output=True)
        if out.returncode != 0:
            raise GitHubError(f"GitHub did not answer {path}: {out.stderr.decode(errors='replace')[:200]}")
        return out.stdout

    def json(self, path, *arguments):
        return json.loads(self.call(path, *arguments) or "null")

    def log(self, job):
        """A job's log, or an empty string when GitHub does not serve it."""
        help_text = subprocess.run([self.gh, "api", "--help"], capture_output=True)
        flags = ["--allow-escape-sequences"] if b"--allow-escape-sequences" in help_text.stdout else []
        try:
            return self.call(f"actions/jobs/{job}/logs", *flags).decode(errors="replace")
        except GitHubError:
            return ""

    def full_pass(self, sha):
        """When a commit passed in full, or None."""
        found = self.json(f"commits/{sha}/check-runs?check_name=full-pass&filter=all&per_page=100")
        passed = [run["completed_at"] for run in found["check_runs"] if run["conclusion"] == "success"]
        return max(passed) if passed and self.nightly_passed(sha) else None

    def nightly_passed(self, sha):
        """Whether this repository's own nightly run of main passed a commit.

        A check run alone does not say who wrote it. A fork's pull request can add a job named
        full-pass, and its check run lands on the fork's head commit. The run that asks this from the
        decide job has not concluded, so it never answers for itself.
        """
        for event in TRUSTED_EVENTS:
            listed = f"actions/workflows/nightly.yml/runs?branch=main&event={event}&status=success&head_sha={sha}"
            if any(
                run.get("head_sha") == sha and run.get("conclusion") == "success" and self.trusted(run)
                for run in self.json(listed)["workflow_runs"]
            ):
                return True
        return False

    def trusted(self, run):
        """Whether a run is this repository's own scheduled or hand-started nightly run.

        A pull request can add a workflow named nightly, from a fork too, and name its branch main.
        """
        return (
            run.get("event") in TRUSTED_EVENTS
            and (run.get("head_repository") or {}).get("full_name") == self.repo
            and (run.get("path") or "").split("@")[0] == WORKFLOW
        )

    def last_full_pass(self):
        """The newest commit of main that a nightly run passed or skipped as passed, and when."""
        # A fork's runs can list here too. Asking by event keeps them from filling the page.
        runs = []
        for event in TRUSTED_EVENTS:
            listed = f"actions/workflows/nightly.yml/runs?branch=main&event={event}&status=success&per_page=30"
            runs += self.json(listed)["workflow_runs"]

        newest = sorted(runs, key=lambda run: run["created_at"], reverse=True)
        sha = next((run["head_sha"] for run in newest if self.trusted(run)), None)
        if not sha:
            return None
        passed = self.full_pass(sha)
        return (sha, passed) if passed else None

    def commits_between(self, base, head):
        """The commits of head that base lacks, oldest first, and how many GitHub counts."""
        commits, total = [], 0
        for page in range(1, COMPARE_PAGES + 1):
            found = self.json(f"compare/{base}...{head}?per_page=100&page={page}")
            total = max(total, found.get("total_commits", 0))
            commits += found["commits"]
            if not found["commits"] or len(commits) >= total:
                break
        return commits, total

    def recent_commits(self, head):
        """The newest commits of head, newest first."""
        commits = []
        for page in range(1, HISTORY_PAGES + 1):
            found = self.json(f"commits?sha={head}&per_page=100&page={page}")
            commits += found
            if len(found) < 100:
                break
        return commits

    def open_issue(self):
        found = self.json("issues?state=open&creator=github-actions%5Bbot%5D&per_page=100")
        for issue in found:
            if issue["title"] == TITLE and "pull_request" not in issue:
                return issue
        return None


def first_try():
    spec = importlib.util.spec_from_file_location("ci_first_try_report", os.path.join(SCRIPTS, "ci-first-try-report.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def merge_of(commit):
    """One line for a commit that merged a pull request or a branch, or None."""
    lines = [line.strip() for line in commit["commit"]["message"].split("\n")]
    subject = lines[0]

    merged = re.match(r"Merge pull request #(\d+)\b", subject)
    if merged:
        title = next((line for line in lines[1:] if line), subject)
        subject = f"#{merged.group(1)} {title}"
    else:
        squashed = re.fullmatch(r"(.*?)\s*\(#(\d+)\)", subject)
        if squashed:
            subject = f"#{squashed.group(2)} {squashed.group(1)}"
        elif len(commit.get("parents", [])) < 2:
            return None

    # The line goes into the issue above the state, so it must not read as the state or end the fence.
    return subject.replace("```", "'''").replace("<!--", "<! --")


def merges_section(github, head):
    """What landed since the last full pass, any of which may hold the failure."""

    def fenced(lines):
        return ["```text", *lines, "```"] if lines else []

    last = github.last_full_pass()
    if not last:
        commits = github.recent_commits(head)
        merges = [line for line in map(merge_of, commits) if line][:HISTORY_MERGES]
        return [
            f"No full run has passed yet. These are the newest {len(merges)} merges among the newest "
            f"{len(commits)} commits of main. Older ones are not listed.",
            "",
            *fenced(merges),
        ]

    commits, total = github.commits_between(last[0], head)
    merges = [line for line in map(merge_of, commits) if line]
    lines = [f"The last full pass was {last[0]}, at {last[1]}.", ""]
    if len(commits) < total:
        lines.extend([f"GitHub handed over {len(commits)} of {total} commits, so the list is cut.", ""])
    if not merges:
        lines.append(f"None of those {len(commits)} commits is a merge.")
    return lines + fenced(merges)


def output(name, value):
    print(f"{name}={value}")
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as handle:
            handle.write(f"{name}={value}\n")


def decide():
    """Any doubt runs the tests."""
    sha, ref = os.environ.get("HEAD_SHA", ""), os.environ.get("HEAD_REF", "")
    run = True
    if ref == "refs/heads/main":
        try:
            if GitHub().full_pass(sha):
                print(f"{sha} already passed in full.")
                run = False
        except (GitHubError, ValueError, KeyError) as problem:
            print(f"Could not look for an earlier pass, so the tests run: {problem}")
    output("run", "true" if run else "false")


def body_of(github, state, run, head):
    lines = [
        f"The newest nightly full run of main did not pass: {run['html_url']} at {head}.",
        "",
        "A test that failed clears with a fix, or with an entry in `spec/flaky-tests.md`, and whoever "
        "lands either one closes this issue. A later full pass clears only the jobs that never ran.",
    ]

    def section(title, items):
        if items:
            lines.extend(["", f"## {title}", ""] + [f"- `{item}`" for item in items])

    lines.extend(["", "No more reruns follow. Start the `nightly` workflow by hand to run it again."])

    section("Failing tests", state["tests"])
    section("Jobs that failed with no test named, or did not finish", state["jobs"])
    section(NEVER_RAN, state["never_ran"])

    lines.extend(["", "## Merges since the last full pass", "", *merges_section(github, head)])

    lines.extend(["", f"<!-- nightly-state {json.dumps(state)} -->"])
    return "\n".join(lines)


def written_state(body):
    """The state marker the report wrote, which is the last one in the body, or None."""
    start = body.rfind(STATE_MARK)
    return STATE.match(body, start) if start >= 0 else None


def cleared(body, state):
    """An issue's body with its jobs that never ran cleared, and everything else as the failure left it."""
    body = re.sub(r"\n## " + NEVER_RAN + r"\n\n(?:- [^\n]*\n)+", "", body.replace("\r\n", "\n"))
    kept = json.dumps({**state, "never_ran": []})
    found = written_state(body)
    return body[: found.start()] + f"{STATE_MARK}{kept} -->" + body[found.end() :]


def state_of(issue):
    found = written_state(issue["body"] or "") if issue else None
    state = json.loads(found.group(1)) if found else {}
    return {name: state.get(name, []) for name in ("tests", "jobs", "never_ran")}


def report():
    github = GitHub()
    run_id, attempt = os.environ.get("RUN_ID", ""), os.environ.get("RUN_ATTEMPT", "")
    if not (run_id.isdigit() and attempt.isdigit()):
        sys.exit("RUN_ID and RUN_ATTEMPT must name a run.")

    run = github.json(f"actions/runs/{run_id}")
    if not github.trusted(run):
        print("The run is not this repository's scheduled or hand-started nightly run, so it is ignored.")
        return
    if run["status"] != "completed" or str(run["run_attempt"]) != attempt:
        print("The run was rerun since, so its newer attempt reports.")
        return
    if run["head_branch"] != "main":
        print("The run tested another branch than main, so it says nothing about main.")
        return

    jobs = github.json(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")["jobs"]
    ran = any(job["name"].startswith("full / ") and job["conclusion"] != "skipped" for job in jobs)
    if not ran and all(job["conclusion"] in ("success", "skipped") for job in jobs):
        print("The run skipped a commit that already passed.")
        return

    head = run["head_sha"]
    passed = any(job["name"] == "full-pass" and job["conclusion"] == "success" for job in jobs)
    issue = github.open_issue()
    state = state_of(issue)

    if passed:
        if not issue:
            print("The full run passed, and no issue is open.")
        elif not written_state(issue["body"] or ""):
            # Nothing says what the issue holds, so a person closes it.
            comment(github, issue["number"], f"{head} passed in full.")
        elif not state["tests"] and not state["jobs"]:
            comment(github, issue["number"], f"{head} passed in full, so the jobs that never ran are cleared.")
            github.call(f"issues/{issue['number']}", "-X", "PATCH", "-f", "state=closed")
        else:
            write(github, issue, cleared(issue["body"], state))
            comment(github, issue["number"], f"{head} passed in full. The failures stay until a fix or a "
                    "flaky-test entry closes this issue.")
        return

    tests, failed, never_ran = set(), set(), []
    parsed = first_try()
    for job in jobs:
        if job["name"] in GATHERING or job["conclusion"] in ("success", "skipped"):
            continue
        if job["conclusion"] == "cancelled" and not job.get("runner_id") and not job.get("steps"):
            never_ran.append(job["name"])
            continue
        named = parsed.failing_tests(parsed.plain(github.log(job["id"])))
        tests |= named
        if not named:
            failed.add(job["name"])

    if not tests and not failed and not never_ran:
        failed = {job["name"] for job in jobs if job["conclusion"] not in ("success", "skipped")} or {"the run"}

    state = {
        "tests": sorted(set(state["tests"]) | tests),
        "jobs": sorted(set(state["jobs"]) | failed),
        "never_ran": sorted(never_ran),
    }
    body = body_of(github, state, run, head)
    if issue:
        write(github, issue, body)
        comment(github, issue["number"], f"The full run of {head} did not pass either: {run['html_url']}")
    else:
        github.call("issues", "-X", "POST", "-f", f"title={TITLE}", "-f", f"body={body}")


def write(github, issue, body):
    github.call(f"issues/{issue['number']}", "-X", "PATCH", "-f", f"body={body}")


def comment(github, number, text):
    github.call(f"issues/{number}/comments", "-X", "POST", "-f", f"body={text}")


def warning():
    """The warning a pull request shows, or None."""
    github = GitHub()
    issue = github.open_issue()
    if issue:
        return f"The nightly full run of main is failing: {issue['html_url']}"

    head = github.json("commits/main")["sha"]
    if github.full_pass(head):
        return None

    last = github.last_full_pass()
    if not last:
        return "No full run of main has passed yet, so a miss of the test selection is not being caught."

    then = datetime.fromisoformat(last[1].replace("Z", "+00:00"))
    hours = (datetime.now(timezone.utc) - then).total_seconds() / 3600
    if hours > OVERDUE_HOURS:
        return f"The last full pass of main was {hours:.0f} hours ago, at {last[0]}. The nightly run is overdue."
    return None


def warn():
    """Never blocks a pull request."""
    try:
        text = warning()
    except (GitHubError, ValueError, KeyError, OSError) as problem:
        print(f"::notice title=Nightly full run::Could not read the nightly run's state: {problem}")
        return

    if not text:
        print("main's full runs are in order.")
        return

    print(f"::warning title=Nightly full run::{text}")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as handle:
            handle.write(f"**Warning:** {text}\n")


def main():
    commands = {"decide": decide, "report": report, "warn": warn}
    if sys.argv[1:2] and sys.argv[1] in commands:
        try:
            commands[sys.argv[1]]()
        except GitHubError as problem:
            sys.exit(str(problem))
        return
    sys.exit("usage: ci-nightly.py decide | report | warn")


if __name__ == "__main__":
    main()
