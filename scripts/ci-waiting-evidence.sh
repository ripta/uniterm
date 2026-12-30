#!/usr/bin/env bash
set -euo pipefail

# Some checks pass only after CI produces something no local run can cause: a failure of one rare
# flake, or enough runs to measure again. This reports each of them from GitHub, so nobody rereads
# CI by hand to learn that nothing changed.
#
# Finished runs never change, so each answer from GitHub is kept under .build and read once.

root="$(cd "$(dirname "$0")/.." && pwd)"
gh="${CI_WAITING_EVIDENCE_GH:-gh}"
repo="${CI_WAITING_EVIDENCE_REPO:-space-armada/uniterm}"
cache="${CI_WAITING_EVIDENCE_CACHE:-$root/.build/ci-waiting-evidence}"
flaky="${CI_WAITING_EVIDENCE_FLAKY:-$root/spec/flaky-tests.md}"

stall_test="ShortcutOwnershipUITests testARemapOntoAnAppletKeyWinsAndWarnsOnce"

# Failures of the shortcut test whose kept log was already read, each as "run attempt job". They
# print as read and do not fire. Each reading is recorded in the test's entry in
# spec/flaky-tests.md.
# 46577169731 1 142402612136: not a Cmd-T stall. Every T event was confirmed and recorded.
read_stalls=(
  "46577169731 1 142402612136"
)

# The first main push whose failed shards upload the kept log. Nothing earlier can hold evidence.
since="2026-11-26T04:23:45Z"

# The end of the window that spec/reports/20261230-ci-first-try-fourth-measurement.md measured.
# Enough later pull request runs make another measurement worth comparing with it.
remeasure_since="${CI_WAITING_EVIDENCE_REMEASURE_SINCE:-2026-12-30T15:18:30Z}"
remeasure_runs="${CI_WAITING_EVIDENCE_REMEASURE_RUNS:-50}"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$cache"

fail() {
  echo "$1" >&2
  exit 1
}

# gh 2.108 refuses to print a log that holds terminal escape sequences unless it gets
# --allow-escape-sequences, and CI logs hold them. An older gh does not know the flag and fails when
# it is passed. A gh whose help fails counts as one that does not know it. The flag goes on log reads
# only.
#
# The help is captured before it is searched. A pipe into grep -q closes on gh at the first match, and
# gh then fails, which pipefail reports as a gh that lacks the flag.
log_flags=()
gh_help="$("$gh" api --help 2>&1)" || gh_help=""
if grep -qF -- --allow-escape-sequences <<<"$gh_help"; then
  log_flags=(--allow-escape-sequences)
fi

# Prints every page of a list endpoint through one filter. The path already holds a query. The
# list filter names the page's items, so an empty page ends the walk. A page whose items all fail
# the filter must not end it.
pages() {
  local path="$1" list="$2" filter="$3" page=1 out

  while :; do
    out="$("$gh" api "$path&per_page=100&page=$page" --jq "\"#\\($list | length)\", ($filter)")" \
      || fail "Could not read $path from GitHub."
    [[ "${out%%$'\n'*}" != "#0" ]] || break

    sed 1d <<<"$out"
    page=$((page + 1))
  done
}

# One line per test job that ran in a run attempt: id, name, conclusion, start, and end. GitHub lists
# a matrix job it skipped under the workflow's unexpanded name, so skipped jobs are left out. The
# nightly run calls the ci workflow, so its jobs are named "full / app (0)".
attempt_jobs() {
  local run="$1" attempt="$2" file="$cache/jobs-$1-$2.tsv"

  if [[ ! -f "$file" ]]; then
    "$gh" api "repos/$repo/actions/runs/$run/attempts/$attempt/jobs?per_page=100" --jq '
      .jobs[] | select(.conclusion != "skipped") |
      select(.name | split(" / ") | last | startswith("app (") or startswith("package (")) |
      [.id, .name, (.conclusion // "none"), .started_at, (.completed_at // "")] | @tsv' \
      >"$scratch/jobs" || fail "Could not list the jobs of run $run attempt $attempt."
    mv "$scratch/jobs" "$file"
  fi

  cat "$file"
}

# The watched test's own started, passed, and failed lines from a job's log. A log GitHub no longer
# serves prints nothing and fails, and is asked for again next time.
job_test_lines() {
  local job="$1" file="$cache/tests-$1.txt"

  if [[ ! -f "$file" ]]; then
    "$gh" api "repos/$repo/actions/jobs/$job/logs" ${log_flags[@]+"${log_flags[@]}"} >"$scratch/log" 2>/dev/null || return 1
    grep -E "Test Case '-\[uniterm_UITests\.$stall_test\]' (started|passed|failed)" \
      "$scratch/log" >"$scratch/tests" || true
    mv "$scratch/tests" "$file"
  fi

  cat "$file"
}

stall_was_read() {
  local entry

  for entry in "${read_stalls[@]}"; do
    [[ "$entry" != "$1" ]] || return 0
  done

  return 1
}

verdict() {
  local lines="$1" test="$2"

  if grep -qF "$test]' failed" <<<"$lines"; then
    echo failed
  elif grep -qF "$test]' passed" <<<"$lines"; then
    echo passed
  elif grep -qF "$test]' started" <<<"$lines"; then
    echo unfinished
  else
    echo absent
  fi
}

: >"$scratch/seen"
: >"$scratch/stall"
: >"$scratch/stall-read"
: >"$scratch/unread"
: >"$scratch/remeasure"

# The nightly run is where main's shards run. Only its own scheduled and hand-started runs are read.
pages "repos/$repo/actions/runs?status=completed&created=%3E%3D$since" .workflow_runs \
  '.workflow_runs[] | select(.name == "ci" or
      (.name == "nightly" and (.event == "schedule" or .event == "workflow_dispatch"))) |
    "\(.id) \(.run_attempt) \(.event) \(.conclusion) \(.created_at)"' >"$scratch/runs"

while read -r run attempts event run_conclusion created; do
  [[ -n "$run" ]] || continue

  ran_tests=0
  subset=0

  for ((attempt = 1; attempt <= attempts; attempt++)); do
    while IFS=$'\t' read -r job name conclusion started _; do
      # A subset's mark is on every test job, a run of package tests alone among them. Only the UI
      # shards hold the watched test.
      if [[ "$name" == *subset* ]]; then
        subset=1
      fi
      if [[ "${name##* / }" != "app ("* ]]; then
        continue
      fi
      ran_tests=1

      # A rerun attempt lists the jobs it did not rerun again, with their first times.
      key="$run $name $started"
      if grep -qxF "$key" "$scratch/seen"; then
        continue
      fi
      echo "$key" >>"$scratch/seen"

      if [[ "$conclusion" == success ]]; then
        continue
      fi

      where="run $run attempt $attempt, $name"

      if ! lines="$(job_test_lines "$job")"; then
        echo "$where" >>"$scratch/unread"
        continue
      fi

      if [[ "$(verdict "$lines" "$stall_test")" == failed ]]; then
        if stall_was_read "$run $attempt $job"; then
          echo "$where" >>"$scratch/stall-read"
        else
          echo "$where" >>"$scratch/stall"
        fi
      fi
    done < <(attempt_jobs "$run" "$attempt")
  done

  # A run that changed only documents skips the test jobs, and a cancelled run has no result. Neither
  # says anything about a first try. A run of a subset is not one to measure with full runs.
  if [[ "$event" == pull_request && "$ran_tests" -eq 1 && "$subset" -eq 0 && "$created" > "$remeasure_since" ]] \
    && [[ "$run_conclusion" == success || "$run_conclusion" == failure ]]; then
    echo "$run" >>"$scratch/remeasure"
  fi
done <"$scratch/runs"

echo "Failures of the remapped shortcut test on CI since $since:"
if [[ -s "$scratch/stall" ]]; then
  echo "  FIRED: read each failed shard's kept log for the Cmd-T events."
  sed 's/^/  /' "$scratch/stall"
else
  echo "  WAITING: none."
fi
if [[ -s "$scratch/stall-read" ]]; then
  echo "  Already read, so not counted:"
  sed 's/^/    read: /' "$scratch/stall-read"
fi

remeasured="$(wc -l <"$scratch/remeasure" | tr -d ' ')"
echo "Pull request runs that ran the tests since $remeasure_since, toward the next first-try measurement:"
if [[ "$remeasured" -ge "$remeasure_runs" ]]; then
  echo "  FIRED: $remeasured of $remeasure_runs. Run make ci-first-try-report SINCE=$remeasure_since and compare it with"
  echo "  spec/reports/20261230-ci-first-try-fourth-measurement.md."
else
  echo "  WAITING: $remeasured of $remeasure_runs."
fi

if [[ -s "$scratch/unread" ]]; then
  echo "Logs GitHub would not serve, so these jobs are not read above:"
  sed 's/^/  /' "$scratch/unread"
fi

# Each flaky-test entry with a Count line, and its streak of clean runs since its fix.
python3 "$root/scripts/flaky-clean-runs.py" --gh "$gh" --repo "$repo" --cache "$cache/flaky" --flaky "$flaky" \
  || fail "Could not count the flaky-test entries' clean runs."
