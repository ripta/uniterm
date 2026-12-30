#!/usr/bin/env bash
set -euo pipefail

# The one required check. It holds each job's result to the plan the changes job made: a planned job
# succeeds, and a job the plan left out is skipped. Anything else fails, so a job that never ran
# cannot pass as one that had nothing to do.

if [[ "${CHANGES_RESULT:-}" != success ]]; then
  echo "Change detection did not succeed." >&2
  exit 1
fi

if [[ "${CHECKS_RESULT:-}" != success ]]; then
  echo "The checks job's result is '${CHECKS_RESULT:-missing}', and every change needs 'success'." >&2
  exit 1
fi

plan="${PLAN:-}"
if ! jq -e '[.package, .app, .swiftpm, .ghostty_offline, .full] | all(type == "boolean")' \
  <<<"$plan" >/dev/null 2>&1; then
  echo "Change detection produced no valid plan." >&2
  exit 1
fi

# Each macOS job, with its plan's name and its result. A job that ends early inside its own steps
# still succeeds.
jobs=(
  "swiftpm swiftpm ${SWIFTPM_RESULT:-}"
  "package package ${PACKAGE_RESULT:-}"
  "app app ${APP_RESULT:-}"
  "ghostty-offline ghostty_offline ${GHOSTTY_OFFLINE_RESULT:-}"
)

failed=false
for job in "${jobs[@]}"; do
  read -r name key result <<<"$job"
  want=skipped
  if [[ "$(jq -r ".$key" <<<"$plan")" == true ]]; then
    want=success
  fi

  if [[ "${result:-}" != "$want" ]]; then
    echo "The $name job's result is '${result:-missing}', and this change needs '$want'." >&2
    failed=true
  fi
done

if [[ "$failed" == true ]]; then
  exit 1
fi

tests="$(jq -r 'if .full then "the full suite"
  elif .package or .app then "a subset of the tests, chosen from the changed files"
  else "no tests" end' <<<"$plan")"
summary="CI passed, having run $tests."

echo "$summary"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  echo "$summary" >>"$GITHUB_STEP_SUMMARY"
fi
