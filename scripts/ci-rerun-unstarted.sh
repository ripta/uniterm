#!/usr/bin/env bash
set -euo pipefail

# Reruns the macOS jobs of a finished ci run that GitHub cancelled because no runner took them.
#
# A rerun happens only when every job that did not pass is one of those, apart from the ci job, which
# only gathers the others' results. A real failure beside them leaves the run alone, since rerunning
# the failed jobs would run the failed test again and could hide a flake.
#
# Any doubt leaves the run alone. That covers an unreadable answer from GitHub, a run someone already
# reran, a closed PR, and a head that is no longer the newest. Rerunning an old head would also cancel
# the newer head's run, since both share one concurrency group.

gh="${CI_RERUN_GH:-gh}"
repo="${GITHUB_REPOSITORY:-}"
run="${RUN_ID:-}"
attempt="${RUN_ATTEMPT:-}"

# One PR once needed 11 attempts. GitHub refuses more than 50 reruns of a run.
max_attempts="${MAX_ATTEMPTS:-15}"

leave() {
  echo "Not rerunning: $1"
  exit 0
}

if ! [[ "$repo" =~ ^[^/[:space:]]+/[^/[:space:]]+$ && "$run" =~ ^[0-9]+$ && "$attempt" =~ ^[0-9]+$ ]]; then
  echo "GITHUB_REPOSITORY, RUN_ID, and RUN_ATTEMPT must name a run." >&2
  exit 1
fi

if [[ "$attempt" -ge "$max_attempts" ]]; then
  leave "attempt $attempt reached the limit of $max_attempts. Rerun it by hand to go on."
fi

if ! state="$("$gh" api "repos/$repo/actions/runs/$run" \
  --jq '"\(.status) \(.run_attempt) \(.event) \(.head_sha) \(.head_branch)"')"; then
  leave "could not read run $run."
fi
read -r status current event head branch <<<"$state"

if [[ "$status" != completed || "$current" != "$attempt" ]]; then
  leave "run $run is at attempt $current, $status, so someone already reran it."
fi

if [[ "$event" == pull_request ]]; then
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

if ! unpassed="$("$gh" api "repos/$repo/actions/runs/$run/attempts/$attempt/jobs?per_page=100" \
  --jq '.jobs[] | select(.name != "ci" and .conclusion != "success" and .conclusion != "skipped")
    | "\(.id) \(.conclusion) \(.runner_id // 0) \(.steps | length) \(.name)"')"; then
  leave "could not read the jobs of run $run."
fi

if [[ -z "$unpassed" ]]; then
  leave "no job apart from ci is left to rerun."
fi

names=()
while read -r id conclusion runner steps name; do
  if [[ "$conclusion" != cancelled || "$runner" != 0 || "$steps" != 0 ]]; then
    leave "$name ended as $conclusion on a runner, so it needs a person."
  fi

  # A newer push cancels a queued job too, and only the message tells the two apart.
  if ! messages="$("$gh" api "repos/$repo/check-runs/$id/annotations" --jq '.[].message')"; then
    leave "could not read why $name was cancelled."
  fi
  if [[ "$messages" != *"The job was not acquired by Runner"* ]]; then
    leave "$name was cancelled for another reason."
  fi
  names+=("$name")
done <<<"$unpassed"

"$gh" run rerun "$run" --failed --repo "$repo"
printf 'Rerunning attempt %s of run %s, since no runner took:\n' "$attempt" "$run"
printf -- '- %s\n' "${names[@]}"
