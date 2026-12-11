#!/usr/bin/env bash
set -euo pipefail

# Some checks pass only after CI produces something no local run can cause: a failure of one rare
# flake, or a job that reaches its time limit. This reports each of them from GitHub, so nobody
# rereads CI by hand to learn that nothing changed.
#
# Finished runs never change, so each answer from GitHub is kept under .build and read once.

root="$(cd "$(dirname "$0")/.." && pwd)"
gh="${CI_WAITING_EVIDENCE_GH:-gh}"
repo="${CI_WAITING_EVIDENCE_REPO:-space-armada/uniterm}"
cache="${CI_WAITING_EVIDENCE_CACHE:-$root/.build/ci-waiting-evidence}"
workflow="${CI_WAITING_EVIDENCE_WORKFLOW:-$root/.github/workflows/ci.yml}"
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

# The end of the window that spec/reports/20261205-ci-first-try-failures.md measured. Enough later
# pull request runs make a second measurement worth comparing with it.
remeasure_since="2026-12-05T19:08:00Z"
remeasure_runs="${CI_WAITING_EVIDENCE_REMEASURE_RUNS:-50}"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$cache"

fail() {
  echo "$1" >&2
  exit 1
}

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

test_step_limit() {
  local minutes
  minutes="$(awk '/id: test$/ { found = 1 } found && /timeout-minutes:/ { print $2; exit }' "$workflow")"
  [[ "$minutes" =~ ^[0-9]+$ ]] || fail "Could not read the test step's time limit from $workflow."

  echo $((minutes * 60))
}

# One line per app job of a run attempt: id, name, conclusion, start, end, and the test step's
# length in seconds.
attempt_jobs() {
  local run="$1" attempt="$2" file="$cache/jobs-$1-$2.tsv"

  if [[ ! -f "$file" ]]; then
    "$gh" api "repos/$repo/actions/runs/$run/attempts/$attempt/jobs?per_page=100" --jq '
      def seconds: sub("\\.[0-9]+"; "") | fromdateiso8601;
      .jobs[] | select(.name | startswith("app (")) |
      ((.steps // []) | map(select(.name | startswith("Shard "))) | first) as $test |
      [.id, .name, (.conclusion // "none"), .started_at, (.completed_at // ""),
       (if $test != null and $test.started_at != null and $test.completed_at != null
        then ($test.completed_at | seconds) - ($test.started_at | seconds) else 0 end)] | @tsv' \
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
    "$gh" api "repos/$repo/actions/jobs/$job/logs" >"$scratch/log" 2>/dev/null || return 1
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

limit="$(test_step_limit)"

: >"$scratch/seen"
: >"$scratch/stall"
: >"$scratch/stall-read"
: >"$scratch/limit"
: >"$scratch/unread"
: >"$scratch/remeasure"

pages "repos/$repo/actions/runs?status=completed&created=%3E%3D$since" .workflow_runs \
  '.workflow_runs[] | select(.name == "ci") |
    "\(.id) \(.run_attempt) \(.event) \(.conclusion) \(.created_at)"' >"$scratch/runs"

while read -r run attempts event run_conclusion created; do
  [[ -n "$run" ]] || continue

  ran_tests=0

  for ((attempt = 1; attempt <= attempts; attempt++)); do
    while IFS=$'\t' read -r job name conclusion started _ test_seconds; do
      ran_tests=1

      # A rerun attempt lists the jobs it did not rerun again, with their first times.
      key="$run $name $started"
      if grep -qxF "$key" "$scratch/seen"; then
        continue
      fi
      echo "$key" >>"$scratch/seen"

      where="run $run attempt $attempt, $name"

      if [[ "$test_seconds" -ge $((limit - 30)) ]]; then
        shard="${name//[^0-9]/}"
        artifact="ui-test-results-shard-$shard-attempt-$attempt"
        uploaded="$("$gh" api "repos/$repo/actions/runs/$run/artifacts?per_page=100" \
          --jq "[.artifacts[] | select(.name == \"$artifact\")] | length")" \
          || fail "Could not list the artifacts of run $run."
        if [[ "$uploaded" -gt 0 ]]; then
          echo "$where: the test step ran $((test_seconds / 60)) minutes, and $artifact was uploaded" >>"$scratch/limit"
        else
          echo "$where: the test step ran $((test_seconds / 60)) minutes, and $artifact is missing" >>"$scratch/limit"
        fi
      fi

      if [[ "$conclusion" == success ]]; then
        continue
      fi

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

  # A run that changed only documents skips the app jobs, and a cancelled run has no result. Neither
  # says anything about a first try.
  if [[ "$event" == pull_request && "$ran_tests" -eq 1 && "$created" > "$remeasure_since" ]] \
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

echo "App jobs whose test step reached its $((limit / 60)) minute limit since $since:"
if [[ -s "$scratch/limit" ]]; then
  echo "  FIRED:"
  sed 's/^/  /' "$scratch/limit"
else
  echo "  WAITING: none."
fi

remeasured="$(wc -l <"$scratch/remeasure" | tr -d ' ')"
echo "Pull request runs that ran the tests since $remeasure_since, toward a second first-try measurement:"
if [[ "$remeasured" -ge "$remeasure_runs" ]]; then
  echo "  FIRED: $remeasured of $remeasure_runs. Run make ci-first-try-report SINCE=$remeasure_since and compare it with"
  echo "  spec/reports/20261205-ci-first-try-failures.md."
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
