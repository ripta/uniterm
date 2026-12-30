#!/usr/bin/env bash
set -euo pipefail

# Reruns the macOS jobs of a finished ci or nightly run that GitHub cancelled because no runner took
# them.
#
# For a ci run, a rerun happens only when every job that did not pass is one of those, apart from the
# jobs that only report. A real failure beside them leaves the run alone, since rerunning the failed
# jobs would run the failed test again and could hide a flake. A head that is no longer the newest is
# left alone too, since rerunning it would also cancel the newer head's run, as both share one
# concurrency group.
#
# The nightly run is one that this repository's schedule, or a hand start, ran from the nightly workflow
# file. A pull request can add a workflow with that name, so the name alone is never trusted.
#
# The nightly run has a group of its own, and its result is wanted even after main has moved on. A job
# of it that no runner took is rerun beside a failed job too, one job at a time, since gh's --failed
# would rerun the failed job with it.
#
# Any doubt leaves the run alone. That covers an unreadable answer from GitHub, a run someone already
# reran, and a closed PR.
#
# It writes settled=true to GITHUB_OUTPUT when no rerun will follow this attempt, so the nightly run's
# result can be reported.

gh="${CI_RERUN_GH:-gh}"
repo="${GITHUB_REPOSITORY:-}"
run="${RUN_ID:-}"
attempt="${RUN_ATTEMPT:-}"

# The workflow whose runs keep going after main moves on.
nightly_path=".github/workflows/nightly.yml"

settle() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'settled=%s\n' "$1" >>"$GITHUB_OUTPUT"
  fi
}

leave() {
  echo "Not rerunning: $1"
  settle "${2:-true}"
  exit 0
}

if ! [[ "$repo" =~ ^[^/[:space:]]+/[^/[:space:]]+$ && "$run" =~ ^[0-9]+$ && "$attempt" =~ ^[0-9]+$ ]]; then
  echo "GITHUB_REPOSITORY, RUN_ID, and RUN_ATTEMPT must name a run." >&2
  exit 1
fi

if ! state="$("$gh" api "repos/$repo/actions/runs/$run" \
  --jq '"\(.status) \(.run_attempt) \(.event) \(.head_sha) \(.head_branch) \(.path) \(.head_repository.full_name)"')"; then
  leave "could not read run $run."
fi
read -r status current event head branch path head_repo <<<"$state"

nightly=false
if [[ "${path%%@*}" == "$nightly_path" && "$head_repo" == "$repo" &&
  ("$event" == schedule || "$event" == workflow_dispatch) ]]; then
  nightly=true
fi

# One PR once needed 11 attempts. A nightly run reruns one job at a time beside a failed job, so it
# takes more. GitHub refuses more than 50 reruns of a run.
max_attempts="${MAX_ATTEMPTS:-15}"
if [[ "$nightly" == true ]]; then
  max_attempts="${MAX_ATTEMPTS:-30}"
fi

if [[ "$attempt" -ge "$max_attempts" ]]; then
  leave "attempt $attempt reached the limit of $max_attempts. Rerun it by hand to go on."
fi

if [[ "$status" != completed || "$current" != "$attempt" ]]; then
  leave "run $run is at attempt $current, $status, so someone already reran it." false
fi

if [[ "$nightly" == true ]]; then
  :
elif [[ "$event" == pull_request ]]; then
  # GitHub's list of a commit's PRs leaves out an open PR from a fork, so this searches the open PRs.
  if ! open="$("$gh" api "repos/$repo/pulls?state=open&per_page=100" \
    --jq ".[] | select(.head.sha == \"$head\") | .number" --paginate)"; then
    leave "could not read the open PRs."
  fi
  if [[ -z "$open" ]]; then
    leave "no open PR has $head as its head."
  fi
else
  if ! newest="$("$gh" api "repos/$repo/commits/$branch" --jq .sha)"; then
    leave "could not read the head of $branch."
  fi
  if [[ "$newest" != "$head" ]]; then
    leave "$branch has moved on from $head."
  fi
fi

# The ci job only gathers the others' results, and full-pass only records them. The nightly run calls
# the ci workflow, so its copy of that job is "full / ci".
jobs_filter='.jobs[] | select(.name != "ci" and .name != "full / ci" and .name != "full-pass"
    and .conclusion != "success" and .conclusion != "skipped")
  | "\(.id) \(.conclusion) \(.runner_id // 0) \(.steps | length) \(.started_at) \(.completed_at) \(.name)"'

if ! unpassed="$("$gh" api "repos/$repo/actions/runs/$run/attempts/$attempt/jobs?per_page=100" \
  --jq "$jobs_filter")"; then
  leave "could not read the jobs of run $run."
fi

if [[ -z "$unpassed" ]]; then
  leave "no job apart from ci is left to rerun."
fi

# A rerun lists the jobs it did not rerun again, with new ids and their first times. Only the job's
# first listing holds the message that says why it was cancelled. A job's name comes from the workflow
# that ran, so it is compared as text and never put into a filter.
first_listing() {
  local id="$1" started="$2" completed="$3" name="$4" earlier listed other_id other_started other_completed other_name

  for ((earlier = 1; earlier < attempt; earlier++)); do
    listed="$("$gh" api "repos/$repo/actions/runs/$run/attempts/$earlier/jobs?per_page=100" \
      --jq '.jobs[] | "\(.id)\t\(.started_at)\t\(.completed_at)\t\(.name)"')" || return 1
    while IFS=$'\t' read -r other_id other_started other_completed other_name; do
      if [[ "$other_name" == "$name" && "$other_started" == "$started" && "$other_completed" == "$completed" ]]; then
        echo "$other_id"
        return 0
      fi
    done <<<"$listed"
  done

  echo "$id"
}

names=()
ids=()
others=0
while read -r id conclusion runner steps started completed name; do
  reason=""
  if [[ "$conclusion" != cancelled || "$runner" != 0 || "$steps" != 0 ]]; then
    reason="$name ended as $conclusion on a runner, so it needs a person."
  else
    listed="$id"
    if [[ "$nightly" == true ]] && ! listed="$(first_listing "$id" "$started" "$completed" "$name")"; then
      leave "could not read the earlier attempts of run $run."
    fi

    # A newer push cancels a queued job too, and only the message tells the two apart.
    if ! messages="$("$gh" api "repos/$repo/check-runs/$listed/annotations" --jq '.[].message')"; then
      leave "could not read why $name was cancelled."
    fi
    if [[ "$messages" != *"The job was not acquired by Runner"* ]]; then
      reason="$name was cancelled for another reason."
    fi
  fi

  if [[ -z "$reason" ]]; then
    names+=("$name")
    ids+=("$id")
  elif [[ "$nightly" == true ]]; then
    echo "Leaving it alone: $reason"
    others=$((others + 1))
  else
    leave "$reason"
  fi
done <<<"$unpassed"

if [[ "${#names[@]}" -eq 0 ]]; then
  leave "no job that no runner took is left."
fi

if [[ "$others" -gt 0 ]]; then
  command=(run rerun --job "${ids[0]}" --repo "$repo")
  names=("${names[0]}")
else
  command=(run rerun "$run" --failed --repo "$repo")
fi

if ! "$gh" "${command[@]}"; then
  # The nightly run must still be reported. Any other run fails this job, which shows the refusal.
  if [[ "$nightly" == true ]]; then
    leave "gh could not rerun run $run."
  fi
  exit 1
fi
settle false

printf 'Rerunning attempt %s of run %s, since no runner took:\n' "$attempt" "$run"
printf -- '- %s\n' "${names[@]}"
