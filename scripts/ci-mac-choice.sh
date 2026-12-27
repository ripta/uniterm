#!/usr/bin/env bash
set -euo pipefail

# Decides whose Macs a run's macOS jobs may use. GetMac's are paid, and GitHub's are free.
#
# github: GitHub's only.
# auto:   GitHub's, except on attempt 5, which uses GetMac's. Later attempts go back to GitHub's, so
#         one automatic run pays for each job at most once.
# getmac: GetMac's on every attempt.
#
# Only a PR whose author can write to this repo may spend money. GitHub is asked each time, and any
# doubt means GitHub's Macs. This repo is public and its membership is private, so never name an
# author here, and never print the answer or the choice made from it.
#
# A rerun keeps the labels its run started with. ci.yml starts a new run when a label changes.
gh="${CI_MAC_GH:-gh}"

label() {
  [[ " ${PR_LABELS:-} " == *" $1 "* ]]
}

author_can_write() {
  local access

  [[ -n "${PR_AUTHOR:-}" && -n "${GITHUB_REPOSITORY:-}" ]] || return 1
  access="$("$gh" api "repos/$GITHUB_REPOSITORY/collaborators/$PR_AUTHOR/permission" --jq .permission 2>/dev/null)" ||
    return 1
  [[ "$access" == admin || "$access" == write ]]
}

mac=github
if [[ "${GITHUB_EVENT_NAME:-}" == pull_request ]] && author_can_write; then
  mac=auto
  if label ci/force-fallback; then mac=getmac; fi
  if label ci/no-fallback; then mac=github; fi
fi

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'mac=%s\n' "$mac" >>"$GITHUB_OUTPUT"
fi
echo "Chose whose Macs this run may use."
