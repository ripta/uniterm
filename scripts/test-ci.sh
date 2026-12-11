#!/usr/bin/env bash
set -euo pipefail

# Real Git history exercises classification and the final status gate, not GitHub's scheduler.
root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
repo="$scratch/repo"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
git init --quiet "$repo"
git -C "$repo" config user.name "CI fixture"
git -C "$repo" config user.email "ci-fixture@example.invalid"
git -C "$repo" config commit.gpgsign false
mkdir -p "$repo/spec/proposals" "$repo/App" "$repo/Licenses"

commit_fixture() {
  local path
  for path in "$@"; do
    if [[ -e "$repo/$path" ]]; then
      git -C "$repo" add -- "$path" || return
    fi
  done
  git -C "$repo" -c core.hooksPath=/dev/null commit --quiet -m "Fixture" -- "$@" || return
  git -C "$repo" rev-parse HEAD
}

expect_changes() {
  local name="$1" event="$2" base="$3" head="$4" expected="$5" actual
  : >"$scratch/output"
  (
    cd "$repo"
    GITHUB_EVENT_NAME="$event" BASE_SHA="$base" HEAD_SHA="$head" \
      GITHUB_OUTPUT="$scratch/output" bash "$root/scripts/ci-changes.sh" >"$scratch/log" 2>&1
  )
  IFS= read -r actual <"$scratch/output"
  if [[ "$actual" != "build_required=$expected" ]]; then
    echo "FAIL: $name: expected $expected, got $actual" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_result() {
  local name="$1" changes="$2" required="$3" package="$4" app="$5" ghostty="$6" expected="$7" actual
  local tested="${8:-}"
  local swiftpm="${9-skipped}"
  if [[ $# -lt 9 && "$required" == true ]]; then
    swiftpm=success
  fi
  if CHANGES_RESULT="$changes" BUILD_REQUIRED="$required" TESTED="$tested" PACKAGE_RESULT="$package" \
    APP_RESULT="$app" GHOSTTY_OFFLINE_RESULT="$ghostty" SWIFTPM_RESULT="$swiftpm" \
    bash "$root/scripts/ci-result.sh" >"$scratch/log" 2>&1; then
    actual=0
  else
    actual=$?
  fi
  if [[ "$actual" != "$expected" ]]; then
    echo "FAIL: $name: expected exit $expected, got $actual" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

printf 'Initial\n' >"$repo/README.md"
printf 'Initial\n' >"$repo/spec/proposals/plan.md"
printf 'Initial\n' >"$repo/App/Main.swift"
printf 'Initial\n' >"$repo/Licenses/LICENSE.md"
initial="$(commit_fixture README.md spec/proposals/plan.md App/Main.swift Licenses/LICENSE.md)"

printf 'Root docs\n' >>"$repo/README.md"
root_docs="$(commit_fixture README.md)"
expect_changes "root Markdown skips on push" push "$initial" "$root_docs" false
expect_changes "root Markdown skips on PR" pull_request "$initial" "$root_docs" false

printf 'Proposal\n' >>"$repo/spec/proposals/plan.md"
spec_docs="$(commit_fixture spec/proposals/plan.md)"
expect_changes "nested spec Markdown skips" pull_request "$root_docs" "$spec_docs" false

printf 'Code\n' >>"$repo/App/Main.swift"
code="$(commit_fixture App/Main.swift)"
expect_changes "code builds" push "$spec_docs" "$code" true

printf 'Later docs\n' >>"$repo/README.md"
later_docs="$(commit_fixture README.md)"
expect_changes "PR includes earlier code commits" pull_request "$initial" "$later_docs" true
expect_changes "push uses before rather than PR history" push "$code" "$later_docs" false

printf 'Mixed\n' >>"$repo/README.md"
printf 'Mixed\n' >>"$repo/App/Main.swift"
mixed="$(commit_fixture README.md App/Main.swift)"
expect_changes "mixed changes build" push "$later_docs" "$mixed" true

printf 'License\n' >>"$repo/Licenses/LICENSE.md"
license="$(commit_fixture Licenses/LICENSE.md)"
expect_changes "bundled Markdown builds" push "$mixed" "$license" true

git -C "$repo" mv App/Main.swift Notes.md
renamed="$(commit_fixture App/Main.swift Notes.md)"
expect_changes "code renamed to Markdown builds" push "$license" "$renamed" true

git -C "$repo" rm --quiet README.md
deleted_docs="$(commit_fixture README.md)"
expect_changes "deleted documentation skips" push "$renamed" "$deleted_docs" false

git -C "$repo" mv Notes.md App/New.swift
renamed_back="$(commit_fixture Notes.md App/New.swift)"
expect_changes "Markdown renamed to code builds" push "$deleted_docs" "$renamed_back" true

printf 'Workflow\n' >"$repo/spec/workflow.yml"
non_markdown="$(commit_fixture spec/workflow.yml)"
expect_changes "non-Markdown spec files build" push "$renamed_back" "$non_markdown" true

odd_path=$'spec/proposals/line\nbreak.md'
printf 'Odd name\n' >"$repo/$odd_path"
odd_doc="$(commit_fixture "$odd_path")"
expect_changes "newline in documentation path is safe" push "$non_markdown" "$odd_doc" false

# A PR compares against the merge base, not changes made only on its base branch.
git -C "$repo" checkout --quiet --detach "$non_markdown"
printf 'Base-only code\n' >>"$repo/App/New.swift"
advanced_base="$(commit_fixture App/New.swift)"
expect_changes "PR uses merge-base comparison" pull_request "$advanced_base" "$odd_doc" false

expect_changes "manual dispatch always builds" workflow_dispatch "$initial" "$root_docs" true
expect_changes "unknown events build" schedule "$initial" "$root_docs" true
expect_changes "initial push builds" push 0000000000000000000000000000000000000000 "$root_docs" true
expect_changes "missing revisions build" push "" "$root_docs" true
expect_changes "unavailable history builds" push aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$root_docs" true
expect_changes "empty diff builds conservatively" push "$root_docs" "$root_docs" true

expect_result "intentional docs skip passes" success false skipped skipped skipped 0
expect_result "successful full build passes" success true success success success 0
expect_result "detector failure fails" failure false skipped skipped skipped 1
expect_result "package failure fails" success true failure success success 1
expect_result "app failure fails" success true success failure success 1
expect_result "Ghostty offline failure fails" success true success success failure 1
expect_result "cancelled job fails" success true success cancelled success 1
expect_result "unexpected skipped job fails" success true success success skipped 1
expect_result "missing job result fails" success true success "" success 1
expect_result "missing decision fails" success "" skipped skipped skipped 1
expect_result "malformed decision fails" success maybe skipped skipped skipped 1
expect_result "unexpected work on docs path fails" success false skipped failure skipped 1
expect_result "unexpected success on docs path fails" success false success skipped skipped 1
expect_result "a tested tree passes with dependency preparation and the offline check" success true skipped skipped success 0 true
expect_result "a tested tree still needs dependency preparation" success true skipped skipped success 1 true failure
expect_result "missing dependency preparation fails" success true success success success 1 false ""
expect_result "a tested tree still needs the offline check" success true skipped skipped failure 1 true
expect_result "a tested tree with a skipped offline check fails" success true skipped skipped skipped 1 true
expect_result "a tested tree that ran the app job fails" success true skipped success success 1 true
expect_result "an untested tree needs every job" success true skipped skipped success 1 false
expect_result "a docs skip cannot carry a tested tree" success false skipped skipped skipped 1 true
expect_result "a malformed tested answer fails" success true skipped skipped success 1 maybe

# GitHub's API is the one outside input to the tested-tree check. The fake answers with JSON shaped
# like GitHub's and applies the script's own --jq filter with jq, so the filters are proved too.
fake_gh="$scratch/fake-gh"
cat >"$fake_gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == api && "$3" == --jq ]] || exit 2
case "$2" in
  */commits/*/pulls) body="$FAKE_PULLS" ;;
  */git/commits/*) body="$FAKE_COMMIT" ;;
  */check-runs\?check_name=ci\&filter=latest) body="$FAKE_CHECKS" ;;
  *) exit 2 ;;
esac
[[ "$body" != fail ]] || exit 1
printf '%s' "$body" | jq -r "$4"
FAKE
chmod +x "$fake_gh"

# A PR branch off main, and GitHub's merge commit for it. The head holds main's previous commit,
# so the merge keeps the head's tree.
git -C "$repo" checkout --quiet --detach "$odd_doc"
printf 'PR\n' >"$repo/App/PR.swift"
pr_head="$(commit_fixture App/PR.swift)"
merged="$(git -C "$repo" commit-tree "$pr_head^{tree}" -p "$odd_doc" -p "$pr_head" -m Merge)"

# Main gains a change and reverts it while the PR is open. The merge's tree still equals the head's,
# but a PR run made between the two tested a merge that held the change.
git -C "$repo" checkout --quiet --detach "$odd_doc"
printf 'Gone\n' >"$repo/App/Gone.swift"
commit_fixture App/Gone.swift >/dev/null
git -C "$repo" rm --quiet App/Gone.swift
reverted="$(commit_fixture App/Gone.swift)"
remerged="$(git -C "$repo" commit-tree "$pr_head^{tree}" -p "$reverted" -p "$pr_head" -m Merge)"

merge_tree="$(git -C "$repo" rev-parse "$pr_head^{tree}")"
other_tree="$(git -C "$repo" rev-parse "$license^{tree}")"

pulls_json() {
  local merge_sha="$1" merged_at="${2:-2026-11-21T00:00:00Z}"
  printf '[{"number":82,"merged_at":"%s","merge_commit_sha":"%s","head":{"sha":"%s"}}]' \
    "$merged_at" "$merge_sha" "$pr_head"
}

checks_json() {
  local conclusions="$1" runs="" conclusion
  for conclusion in $conclusions; do
    runs+="${runs:+,}{\"name\":\"ci\",\"conclusion\":\"$conclusion\"}"
  done
  printf '{"total_count":%s,"check_runs":[%s]}' "$(wc -w <<<"$conclusions")" "$runs"
}

expect_tested() {
  local name="$1" event="$2" head="$3" pulls="$4" commit="$5" checks="$6" expected="$7" actual
  : >"$scratch/output"
  (
    cd "$repo"
    GITHUB_EVENT_NAME="$event" HEAD_SHA="$head" GITHUB_REPOSITORY=example/repo \
      CI_TESTED_TREE_GH="$fake_gh" FAKE_PULLS="$pulls" FAKE_COMMIT="$commit" FAKE_CHECKS="$checks" \
      GITHUB_OUTPUT="$scratch/output" bash "$root/scripts/ci-tested-tree.sh" >"$scratch/log" 2>&1
  )
  IFS= read -r actual <"$scratch/output"
  if [[ "$actual" != "tested=$expected" ]]; then
    echo "FAIL: $name: expected $expected, got $actual" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

same_tree="{\"sha\":\"$pr_head\",\"tree\":{\"sha\":\"$merge_tree\"}}"
passed="$(checks_json success)"

expect_tested "a merge of a passing PR's exact tree is tested" push "$merged" \
  "$(pulls_json "$merged")" "$same_tree" "$passed" true
expect_tested "a PR head with another tree is untested" push "$merged" \
  "$(pulls_json "$merged")" "{\"tree\":{\"sha\":\"$other_tree\"}}" "$passed" false
expect_tested "a failed ci check is untested" push "$merged" \
  "$(pulls_json "$merged")" "$same_tree" "$(checks_json failure)" false
expect_tested "a ci check still running is untested" push "$merged" \
  "$(pulls_json "$merged")" "$same_tree" '{"total_count":1,"check_runs":[{"name":"ci","conclusion":null}]}' false
expect_tested "no ci check is untested" push "$merged" \
  "$(pulls_json "$merged")" "$same_tree" "$(checks_json "")" false
expect_tested "two ci checks are untested" push "$merged" \
  "$(pulls_json "$merged")" "$same_tree" "$(checks_json "success success")" false
expect_tested "an unmerged PR is untested" push "$merged" \
  "$(pulls_json "$merged" null | sed 's/"null"/null/')" "$same_tree" "$passed" false
expect_tested "a PR that only contains the commit is untested" push "$merged" \
  "$(pulls_json "$license")" "$same_tree" "$passed" false
expect_tested "two merged PRs naming the commit are untested" push "$merged" \
  "[$(pulls_json "$merged" | tr -d '[]'),$(pulls_json "$merged" | tr -d '[]')]" "$same_tree" "$passed" false
expect_tested "an unreadable PR list is untested" push "$merged" fail "$same_tree" "$passed" false
expect_tested "an unreadable PR head is untested" push "$merged" "$(pulls_json "$merged")" fail "$passed" false
expect_tested "an unreadable ci check is untested" push "$merged" "$(pulls_json "$merged")" "$same_tree" fail false
expect_tested "a PR event is never tested" pull_request "$merged" \
  "$(pulls_json "$merged")" "$same_tree" "$passed" false
expect_tested "a manual run is never tested" workflow_dispatch "$merged" \
  "$(pulls_json "$merged")" "$same_tree" "$passed" false
expect_tested "a malformed head is untested" push "not-a-sha" \
  "$(pulls_json "$merged")" "$same_tree" "$passed" false
expect_tested "a merge after main changed and changed back is untested" push "$remerged" \
  "$(pulls_json "$remerged")" "$same_tree" "$passed" false
expect_tested "a squash merge whose head is not in the clone is untested" push "$merged" \
  "$(pulls_json "$merged" | sed "s/$pr_head/2222222222222222222222222222222222222222/")" "$same_tree" "$passed" false
expect_tested "a head missing locally is untested" push aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  "$(pulls_json aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)" "$same_tree" "$passed" false

# The offline job looks up main's Ghostty cache by the setup action's key. A key that drifted would
# miss on every tested push, and each one would rebuild Ghostty.
ghostty_keys() {
  grep -h -o 'key: ghostty-\${{ runner.arch }}-.*' "$@" | sort -u
}
setup_key="$(ghostty_keys "$root/.github/actions/macos-setup/action.yml")"
workflow_key="$(ghostty_keys "$root/.github/workflows/ci.yml")"
if [[ -z "$setup_key" || "$setup_key" != "$workflow_key" ]]; then
  echo "FAIL: the workflow's Ghostty cache key '$workflow_key' differs from the setup action's '$setup_key'" >&2
  exit 1
fi
echo "PASS: the offline job looks up the setup action's Ghostty cache key"

# The proven key must change with every input of the offline rebuild, and must never repeat on a
# runner that reports no image version.
proof="$scratch/proof"
proof_inputs=(ghostty.pin scripts/build-ghostty.sh scripts/ghostty-offline-check.sh
  scripts/ghostty-proof-key.sh .github/workflows/ci.yml .github/actions/macos-setup/action.yml)
for path in "${proof_inputs[@]}"; do
  mkdir -p "$proof/$(dirname "$path")"
  cp "$root/$path" "$proof/$path"
done

proof_key() {
  env -u GITHUB_OUTPUT GHOSTTY_PROOF_ROOT="$proof" RUNNER_ARCH=ARM64 "$@" \
    bash "$root/scripts/ghostty-proof-key.sh" | sed -n 's/^key=//p'
}

expect_keys() {
  local name="$1" relation="$2" first="$3" second="$4"
  if [[ -z "$first" || -z "$second" ]]; then
    echo "FAIL: $name: a key was empty" >&2
    exit 1
  fi
  if [[ "$relation" == same && "$first" != "$second" ]] ||
    [[ "$relation" == different && "$first" == "$second" ]]; then
    echo "FAIL: $name: expected $relation keys, got $first and $second" >&2
    exit 1
  fi
  echo "PASS: $name"
}

image=(ImageOS=macos26 ImageVersion=20261101.1)
baseline="$(proof_key "${image[@]}")"

expect_keys "same inputs and image give the same key" same "$baseline" "$(proof_key "${image[@]}")"
expect_keys "a new runner image changes the key" different "$baseline" \
  "$(proof_key ImageOS=macos26 ImageVersion=20261108.1)"

for path in "${proof_inputs[@]}"; do
  cp "$proof/$path" "$scratch/saved"
  printf '\n# changed\n' >>"$proof/$path"
  expect_keys "a change to $path changes the key" different "$baseline" "$(proof_key "${image[@]}")"
  cp "$scratch/saved" "$proof/$path"
done

expect_keys "restored inputs give the first key again" same "$baseline" "$(proof_key "${image[@]}")"

unknown_first="$(proof_key ImageOS= ImageVersion= GITHUB_RUN_ID=7 GITHUB_RUN_ATTEMPT=1)"
unknown_second="$(proof_key ImageOS= ImageVersion= GITHUB_RUN_ID=7 GITHUB_RUN_ATTEMPT=1)"
expect_keys "no image version never repeats a key" different "$unknown_first" "$unknown_second"

rm "$proof/ghostty.pin"
if proof_key "${image[@]}" >/dev/null 2>&1 && [[ -n "$(proof_key "${image[@]}" 2>/dev/null)" ]]; then
  echo "FAIL: a missing input still produced a key" >&2
  exit 1
fi
echo "PASS: a missing input produces no key"

# The swift test watchdog samples with macOS's `sample`, so it is proved only on macOS. The changes
# job runs these checks on Linux, and the package job runs them again on macOS.
if [[ "$(uname -s)" != Darwin ]]; then
  echo "SKIP: the package test time limit runs only on macOS"
  exit 0
fi

# The watchdog runs fake test commands. A copy of `sleep` named xctest stands in for the test
# process, so the abort path runs against a real child without building any tests. macOS kills a
# copied system binary at launch, so the copy is signed again, ad hoc.
watch_dir="$scratch/watch"
mkdir -p "$watch_dir"
cp /bin/sleep "$watch_dir/xctest"
codesign --force --sign - "$watch_dir/xctest" 2>/dev/null

cat >"$watch_dir/passing" <<'FAKE'
#!/usr/bin/env bash
echo "Test Case '-[Suite testOne]' started."
echo "Test Case '-[Suite testOne]' passed (0.001 seconds)."
echo "after the tests"
FAKE

cat >"$watch_dir/failing" <<'FAKE'
#!/usr/bin/env bash
echo "Test Case '-[Suite testOne]' started."
echo "Test Case '-[Suite testOne]' failed (0.001 seconds)."
exit 3
FAKE

cat >"$watch_dir/stuck" <<FAKE
#!/usr/bin/env bash
echo "Test Case '-[Suite testStuck]' started."
"$watch_dir/xctest" 60
FAKE

cat >"$watch_dir/slow-run" <<'FAKE'
#!/usr/bin/env bash
for name in testFirst testSecond testThird; do
  echo "Test Case '-[Suite $name]' started."
  sleep 1.5
  echo "Test Case '-[Suite $name]' passed (1.500 seconds)."
done
FAKE

chmod +x "$watch_dir/passing" "$watch_dir/failing" "$watch_dir/stuck" "$watch_dir/slow-run"

# The folder a watched run keeps a hung test's evidence in. Empty keeps none, whatever the caller's
# environment names.
watch_keep=""

run_watch() {
  local limit="$1" command="$2"
  RUN_SWIFT_TESTS_POLL=1 RUN_SWIFT_TESTS_GRACE=5 \
    RUN_SWIFT_TESTS_KEEP="$watch_keep" RUN_SWIFT_TESTS_KEEP_COUNT=2 \
    bash "$root/scripts/run-swift-tests.sh" "$limit" "$watch_dir/$command" \
    >"$scratch/watch-out" 2>"$scratch/watch-err"
}

expect_watch_status() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$actual" != "$expected" ]]; then
    echo "FAIL: $name: expected exit $expected, got $actual" >&2
    cat "$scratch/watch-out" "$scratch/watch-err" >&2
    exit 1
  fi
}

expect_watch_text() {
  local name="$1" file="$2" text="$3"
  if ! grep -qF -- "$text" "$scratch/$file"; then
    echo "FAIL: $name: $file lacks: $text" >&2
    cat "$scratch/watch-out" "$scratch/watch-err" >&2
    exit 1
  fi
}

status=0
run_watch 30 passing || status=$?
expect_watch_status "a passing run passes its status through" 0 "$status"
expect_watch_text "a passing run passes its output through" watch-out "after the tests"
if [[ -s "$scratch/watch-err" ]]; then
  echo "FAIL: a passing run wrote to standard error" >&2
  cat "$scratch/watch-err" >&2
  exit 1
fi
echo "PASS: a passing run is passed through untouched"

# CI's runners have only macOS's bash 3.2. When it reaps the stopped watcher before the script waits
# for it, it prints a "Terminated" notice on the script's standard error. That depends on timing, so
# the run is repeated under load until a regression would almost surely show.
quiet_failures=0
for batch in 1 2 3 4 5 6 7 8; do
  for slot in 1 2 3 4 5 6 7 8; do
    (
      RUN_SWIFT_TESTS_POLL=1 RUN_SWIFT_TESTS_GRACE=5 RUN_SWIFT_TESTS_KEEP="" \
        /bin/bash "$root/scripts/run-swift-tests.sh" 30 "$watch_dir/passing" \
        >/dev/null 2>"$scratch/quiet-err-$slot" || true
    ) &
  done
  wait

  for slot in 1 2 3 4 5 6 7 8; do
    if [[ -s "$scratch/quiet-err-$slot" ]]; then
      quiet_failures=$((quiet_failures + 1))
      cp "$scratch/quiet-err-$slot" "$scratch/quiet-err"
    fi
  done
done
if ((quiet_failures > 0)); then
  echo "FAIL: $quiet_failures of 64 passing runs under /bin/bash wrote to standard error" >&2
  cat "$scratch/quiet-err" >&2
  exit 1
fi
echo "PASS: passing runs under /bin/bash stay quiet"

# A UI test build signs the helpers with Xcode's test exceptions, and a later plain build in the same
# folder keeps the app's copies of them. So the UI tests must never build where the helper sandbox
# probes and `make run` read the app.
derived_data_paths() {
  local output status=0
  output=$(make -C "$root" -n $1) || status=$?
  if [[ $status -ne 0 ]]; then
    echo "Error: make -n $1 failed with status $status" >&2
    return $status
  fi
  echo "$output" | grep -o -- '-derivedDataPath [^ ]*' | sort -u
}

test_build_paths="$(derived_data_paths test-app)"
for target in build test-helper-sandbox; do
  if [[ -z "$test_build_paths" ]] || [[ "$(derived_data_paths "$target")" == "$test_build_paths" ]]; then
    echo "FAIL: make test-app builds into the same folder as make $target: $test_build_paths" >&2
    exit 1
  fi
done
echo "PASS: the UI tests build apart from the app the helper sandbox probes"

# test-app-shard uses TEST_DERIVED_DATA like test-app.
shard_build_paths="$(derived_data_paths "test-app-shard SHARD=0 SHARDS=1")"
if [[ -z "$shard_build_paths" ]] || [[ "$shard_build_paths" != "$test_build_paths" ]]; then
  echo "FAIL: make test-app-shard builds into a different folder than make test-app" >&2
  echo "  test-app: $test_build_paths" >&2
  echo "  test-app-shard: $shard_build_paths" >&2
  exit 1
fi
for target in build test-helper-sandbox; do
  if [[ "$shard_build_paths" == "$(derived_data_paths "$target")" ]]; then
    echo "FAIL: make test-app-shard builds into the same folder as make $target: $shard_build_paths" >&2
    exit 1
  fi
done
echo "PASS: test-app-shard builds into the same folder as test-app"

status=0
run_watch 30 failing || status=$?
expect_watch_status "a failing run passes its status through" 3 "$status"
echo "PASS: a failing run keeps its status"

status=0
started_at="$(date +%s)"
run_watch 2 stuck || status=$?
elapsed=$(($(date +%s) - started_at))
if [[ "$status" == 0 ]]; then
  echo "FAIL: a stuck test passed" >&2
  exit 1
fi
expect_watch_text "a stuck test is named" watch-err "-[Suite testStuck] has run for"
expect_watch_text "a stuck test process is sampled" watch-err "sampling test process"
expect_watch_text "a stuck test process is aborted" watch-err "aborting test process"
if ((elapsed > 40)); then
  echo "FAIL: a stuck test took $elapsed s to end" >&2
  exit 1
fi
echo "PASS: a stuck test is named, sampled, and aborted"

# The aborted test process dies of SIGABRT, and the fixture's shell reports that as 128 plus 6. The
# capture must leave that status alone, kept or not.
expect_watch_status "a stuck test fails with the abort's status" 134 "$status"
expect_watch_text "an unkept capture says so" watch-err "so it is only printed above"
expect_watch_text "an unkept capture is still printed" watch-err "== sample of test process"
if [[ -e "$scratch/kept-hangs" ]]; then
  echo "FAIL: a run with no keep folder wrote one" >&2
  exit 1
fi
echo "PASS: with no keep folder, a stuck test's evidence is printed and nothing is written"

# Two older captures wait in the keep folder, and the fixture keeps two. So the run must leave its
# own capture and the newer of the old ones.
watch_keep="$scratch/kept-hangs"
mkdir -p "$watch_keep"
echo "oldest" >"$watch_keep/hang-20000101-000000-1.txt"
echo "older" >"$watch_keep/hang-20000101-000001-2.txt"

status=0
run_watch 2 stuck || status=$?
watch_keep=""
expect_watch_status "a stuck test with a keep folder fails with the abort's status" 134 "$status"

new_captures=()
for capture in "$scratch/kept-hangs"/hang-*.txt; do
  case "$capture" in
    */hang-20000101-*) ;;
    *) new_captures+=("$capture") ;;
  esac
done

if [[ ${#new_captures[@]} -ne 1 ]]; then
  echo "FAIL: a stuck test kept ${#new_captures[@]} captures, not 1" >&2
  ls "$scratch/kept-hangs" >&2
  cat "$scratch/watch-err" >&2
  exit 1
fi

cp "${new_captures[0]}" "$scratch/kept-capture"
expect_watch_text "a kept capture names the test" kept-capture "test: -[Suite testStuck]"
expect_watch_text "a kept capture holds a sample" kept-capture "== sample of test process"
expect_watch_text "a kept capture's path is printed" watch-err "its evidence is kept in ${new_captures[0]}"
if ! grep -qE '^[0-9]{2}:[0-9]{2}:[0-9]{2} [0-9]+ .* -\[Suite testStuck\]$' "$scratch/kept-capture"; then
  echo "FAIL: a kept capture holds no thread-log line for the stuck test" >&2
  cat "$scratch/kept-capture" >&2
  exit 1
fi
echo "PASS: a stuck test keeps one capture with its name, a sample, and its thread log"

if [[ -e "$scratch/kept-hangs/hang-20000101-000000-1.txt" || ! -e "$scratch/kept-hangs/hang-20000101-000001-2.txt" ]] ||
  [[ "$(ls "$scratch/kept-hangs" | wc -l | tr -d ' ')" != 2 ]]; then
  echo "FAIL: the keep folder does not hold the two newest captures" >&2
  ls "$scratch/kept-hangs" >&2
  exit 1
fi
echo "PASS: the keep folder holds only the newest captures"

# A hung test's own children outlive its abort, since the abort signals the test process alone. A
# copy of bash named xctest stands in for a test process that started a helper.
mkdir -p "$watch_dir/family"
cp /bin/bash "$watch_dir/family/xctest"
codesign --force --sign - "$watch_dir/family/xctest" 2>/dev/null

cat >"$watch_dir/stuck-family" <<FAKE
#!/usr/bin/env bash
echo "Test Case '-[Suite testFamily]' started."
"$watch_dir/family/xctest" -c 'sleep 300 & echo \$! >"\$0"; wait' "$watch_dir/child-pid"
FAKE
chmod +x "$watch_dir/stuck-family"

status=0
run_watch 2 stuck-family || status=$?
child="$(cat "$watch_dir/child-pid" 2>/dev/null || true)"
if [[ -z "$child" ]]; then
  echo "FAIL: the stuck test's child never started" >&2
  cat "$scratch/watch-out" "$scratch/watch-err" >&2
  exit 1
fi
if kill -0 "$child" 2>/dev/null; then
  kill -KILL "$child" 2>/dev/null || true
  echo "FAIL: a stuck test's child outlived the abort" >&2
  cat "$scratch/watch-err" >&2
  exit 1
fi
expect_watch_status "a stuck test with a child fails with the abort's status" 134 "$status"
echo "PASS: a stuck test's children end with it"

status=0
run_watch 2 slow-run || status=$?
expect_watch_status "a run longer than the limit, of short tests, passes" 0 "$status"
expect_watch_text "a run longer than the limit keeps every test" watch-out "-[Suite testThird]' passed"
echo "PASS: the limit applies to each test, not to the run"

# The UI test split divides classes by test count into contiguous ranges of the name-sorted list.
# A class whose test midpoint lands exactly on a cut has one defined owner. This checks every shard
# and verifies the union covers all classes exactly once.
expect_split() {
  local name="$1" total_shards="$2" fixture="$3"
  shift 3
  local expected_shards=("$@")

  local list="$scratch/split-list.txt"
  local count_file="$scratch/split-count.txt"
  printf '%s\n' "$fixture" >"$list"

  local all_classes="$(echo "$fixture" | awk '{print $1}' | LC_ALL=C sort)"
  local union=""

  for ((shard=0; shard<total_shards; shard++)); do
    local stdout
    stdout="$("$root/scripts/shard-ui-tests.sh" "$shard" "$total_shards" "$list" "$count_file")" || {
      echo "FAIL: $name: shard $shard failed" >&2
      exit 1
    }
    local actual="$(echo "$stdout" | tr '\n' ' ' | sed 's/ *$//')"
    local expected="${expected_shards[$shard]}"
    if [[ "$actual" != "$expected" ]]; then
      echo "FAIL: $name: shard $shard expected '$expected', got '$actual'" >&2
      exit 1
    fi
    union="$union $actual"
  done

  local union_sorted="$(echo "$union" | tr ' ' '\n' | grep -v '^$' | LC_ALL=C sort)"
  if [[ "$union_sorted" != "$all_classes" ]]; then
    echo "FAIL: $name: union does not match all classes" >&2
    echo "  all classes: $all_classes" >&2
    echo "  union: $union_sorted" >&2
    exit 1
  fi

  echo "PASS: $name"
}

expect_split_error() {
  local name="$1" total_shards="$2" fixture="$3" error_text="$4"
  local list="$scratch/split-list.txt"
  local count_file="$scratch/split-count.txt"
  printf '%s\n' "$fixture" >"$list"
  local output
  if output="$("$root/scripts/shard-ui-tests.sh" 0 "$total_shards" "$list" "$count_file" 2>&1)"; then
    echo "FAIL: $name: shard-ui-tests.sh passed when it should have failed" >&2
    exit 1
  fi
  if ! echo "$output" | grep -qF "$error_text"; then
    echo "FAIL: $name: error lacks: $error_text" >&2
    echo "$output" >&2
    exit 1
  fi
  echo "PASS: $name"
}

# Two shards, 10 tests in 3 classes. Each shard gets 5 tests. B's midpoint at 3.5 is before the cut
# at 5, so B goes to shard 0 with A.
expect_split "two shards balanced" 2 "A 2
B 3
C 5" "A B" "C"

# Three shards, 15 tests in 5 classes. Each shard gets 5 tests. B's midpoint at 5 lands exactly on
# the first cut, so B goes to shard 0.
expect_split "three shards with exact cut" 3 "A 3
B 4
C 3
D 2
E 3" "A B" "C" "D E"

# Three shards with fractional share. Total 10, each shard gets 3.33. A's midpoint 1.5 < 3.33 goes
# to shard 0. B's midpoint 3.5 > 3.33 and < 6.67 goes to shard 1. C's midpoint 7 > 6.67 goes to
# shard 2.
expect_split "three shards fractional" 3 "A 3
B 1
C 6" "A" "B" "C"

# Real 33-class listing, 206 tests over 3 shards. Shard 0 gets 69 tests (10 classes), shard 1 gets
# 67 tests (10 classes), shard 2 gets 70 tests (13 classes).
expect_split "real 33-class listing" 3 "BrowserRemoteUITests 1
BrowserUITests 12
CommandPaletteUITests 13
ControllerConsentUITests 9
ControllerRunUITests 1
DataViewerUITests 10
DockedPaletteUITests 7
ExecPaneUITests 2
FormLayoutUITests 1
ImageViewerUITests 13
LaunchServicesOpenUITests 2
LauncherUITests 7
LayoutUITests 7
MapViewerUITests 12
OpenPanelUITests 1
PaneControlUITests 1
PaneTreeUITests 10
PendingRequestsUITests 2
PresentationUITests 1
QuestionsUITests 24
QuestionsWireUITests 3
ReplCapabilityUITests 1
ReplUITests 7
ScriptOpenUITests 2
ScriptRunUITests 2
ShortcutOwnershipUITests 7
StatusBarUITests 5
TabsUITests 6
TerminalLinkUITests 2
TerminalUITests 11
TextViewerUITests 14
WindowChromeUITests 4
WindowsUITests 6" \
"BrowserRemoteUITests BrowserUITests CommandPaletteUITests ControllerConsentUITests ControllerRunUITests DataViewerUITests DockedPaletteUITests ExecPaneUITests FormLayoutUITests ImageViewerUITests" \
"LaunchServicesOpenUITests LauncherUITests LayoutUITests MapViewerUITests OpenPanelUITests PaneControlUITests PaneTreeUITests PendingRequestsUITests PresentationUITests QuestionsUITests" \
"QuestionsWireUITests ReplCapabilityUITests ReplUITests ScriptOpenUITests ScriptRunUITests ShortcutOwnershipUITests StatusBarUITests TabsUITests TerminalLinkUITests TerminalUITests TextViewerUITests WindowChromeUITests WindowsUITests"

# One shard gets everything.
expect_split "one shard" 1 "A 2
B 3
C 5" "A B C"

# Empty listing fails.
expect_split_error "empty listing fails" 1 "" "no classes in listing"

# Zero tests fails.
expect_split_error "zero tests fails" 1 "A 0" "test count must be a positive integer"

# Invalid format fails.
expect_split_error "invalid format fails" 1 "A" "invalid line format"

# The follow-up step exists for a test step that its timeout stopped before it collected the kept
# log. A shard whose tests failed already collected one, and collecting again would replace it with
# a log whose window ends later. The step's script runs against a fake collector that records its
# calls, so the test proves what the workflow's own script does, not GitHub's scheduling of it.
followup_script() {
  awk '
    /- name: Collect kept log if test step did not complete/ { found = 1; next }
    found && /^        run: \|$/ { body = 1; next }
    body && /^$/ { print; next }
    body && /^          / { sub(/^          /, ""); print; next }
    body { exit }
  ' "$root/.github/workflows/ci.yml" | sed 's/\${{ strategy.job-index }}/0/g'
}

expect_followup() {
  local name="$1" kept_before="$2" expected_calls="$3" expected_log="$4" calls log
  local dir="$scratch/followup-$RANDOM"
  mkdir -p "$dir/scripts" "$dir/.build/DerivedData-test"
  printf '1700000000\n' >"$dir/.build/DerivedData-test/ui-test-start-time.txt"
  cat >"$dir/scripts/collect-ui-test-log.sh" <<'FAKE'
#!/usr/bin/env bash
echo "collected" >>"$(dirname "$0")/../calls"
echo "second copy" >"$2"
FAKE
  chmod +x "$dir/scripts/collect-ui-test-log.sh"
  if [[ -n "$kept_before" ]]; then
    printf '%s\n' "$kept_before" >"$dir/.build/DerivedData-test/ui-test-kept-log-shard-0.txt.gz"
  fi
  followup_script >"$dir/followup.sh"
  if [[ ! -s "$dir/followup.sh" ]]; then
    echo "FAIL: $name: the follow-up step's script was not found in ci.yml" >&2
    exit 1
  fi
  (cd "$dir" && bash followup.sh >"$dir/out" 2>&1) || {
    echo "FAIL: $name: the follow-up script failed" >&2
    cat "$dir/out" >&2
    exit 1
  }
  calls=0
  [[ -f "$dir/calls" ]] && calls="$(wc -l <"$dir/calls" | tr -d ' ')"
  log="$(cat "$dir/.build/DerivedData-test/ui-test-kept-log-shard-0.txt.gz" 2>/dev/null || true)"
  if [[ "$calls" != "$expected_calls" || "$log" != "$expected_log" ]]; then
    echo "FAIL: $name: expected $expected_calls collection(s) and log \"$expected_log\", got $calls and \"$log\"" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_followup "a shard that failed its tests keeps the log its test step collected" "first copy" 0 "first copy"
expect_followup "a shard stopped by its timeout gets a log from the follow-up step" "" 1 "second copy"

# The waiting-evidence report reads only GitHub. The fake serves one file per endpoint and applies
# the script's own --jq filter, so the filters are proved too. A log with no file is one GitHub no
# longer serves.
evidence="$scratch/evidence"
mkdir -p "$evidence"
evidence_gh="$scratch/evidence-gh"
cat >"$evidence_gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == api ]] || exit 2
path="${2#repos/example/repo/}"
case "$path" in
  actions/runs\?*page=1) file=runs.json ;;
  actions/runs\?*) file=empty-runs.json ;;
  actions/runs/*/attempts/*/jobs\?*)
    path="${path#actions/runs/}"
    file="jobs-${path%%/*}-$(sed -E 's|.*/attempts/([0-9]+)/.*|\1|' <<<"$path").json"
    ;;
  actions/runs/*/artifacts\?*)
    path="${path#actions/runs/}"
    file="artifacts-${path%%/*}.json"
    ;;
  actions/jobs/*/logs)
    path="${path#actions/jobs/}"
    file="log-${path%%/*}.txt"
    ;;
  *) exit 2 ;;
esac
[[ -f "$FAKE_EVIDENCE/$file" ]] || exit 1
if [[ "${3:-}" == --jq ]]; then
  jq -r "$4" "$FAKE_EVIDENCE/$file"
else
  cat "$FAKE_EVIDENCE/$file"
fi
FAKE
chmod +x "$evidence_gh"

evidence_job() {
  local id="$1" shard="$2" conclusion="$3" started="$4" completed="$5" test_end="$6"
  printf '{"id":%s,"name":"app (%s)","conclusion":"%s","started_at":"%s","completed_at":"%s","steps":[{"name":"Shard %s of 3","started_at":"%s","completed_at":"%s"}]}' \
    "$id" "$shard" "$conclusion" "$started" "$completed" "$shard" "$started" "$test_end"
}

evidence_log() {
  local job="$1" test="$2" result="$3"
  printf "2026-11-27T00:00:00.0000000Z Test Case '-[uniterm_UITests.%s]' %s (1.000 seconds).\n" \
    "$test" "$result" >>"$evidence/log-$job.txt"
}

# Another test's lines share the logs, and the report must ignore them.
other="LauncherUITests testAShortPaneKeepsTheFilterBoxAndScrollsToTheLastEntry"
shortcut="ShortcutOwnershipUITests testARemapOntoAnAppletKeyWinsAndWarnsOnce"
printf '{"workflow_runs":[]}' >"$evidence/empty-runs.json"
printf '# Flaky Tests\n\n## Potential\n\n### An entry with no Count line\n\n- Seen: once.\n' >"$evidence/flaky-none.md"
printf '{"artifacts":[]}' >"$evidence/artifacts-3.json"
printf '      - id: tested\n        timeout-minutes: 5\n      - id: test\n        timeout-minutes: 38\n' \
  >"$evidence/ci.yml"

# Run 1 failed the shortcut test. Run 2 failed a shard and reran it. Run 3's first shard ran to the
# test step's limit, and its log is gone. Only run 5 counts toward the second first-try measurement:
# run 2 is too early, run 6 is a push, run 7 was cancelled, and run 8 ran no app job.
cat >"$evidence/runs.json" <<'RUNS'
{"workflow_runs":[
  {"id":1,"name":"ci","run_attempt":1,"created_at":"2026-11-27T09:00:00Z"},
  {"id":2,"name":"ci","run_attempt":2,"event":"pull_request","conclusion":"success","created_at":"2026-11-27T11:00:00Z"},
  {"id":3,"name":"ci","run_attempt":1,"created_at":"2026-11-27T12:00:00Z"},
  {"id":4,"name":"other","run_attempt":1,"created_at":"2026-11-27T12:00:00Z"},
  {"id":5,"name":"ci","run_attempt":1,"event":"pull_request","conclusion":"success","created_at":"2026-12-06T09:00:00Z"},
  {"id":6,"name":"ci","run_attempt":1,"event":"push","conclusion":"success","created_at":"2026-12-06T10:00:00Z"},
  {"id":7,"name":"ci","run_attempt":1,"event":"pull_request","conclusion":"cancelled","created_at":"2026-12-06T11:00:00Z"},
  {"id":8,"name":"ci","run_attempt":1,"event":"pull_request","conclusion":"success","created_at":"2026-12-06T12:00:00Z"}]}
RUNS
printf '{"jobs":[{"id":9,"name":"package","conclusion":"success","started_at":"2026-11-27T09:00:00Z","completed_at":"2026-11-27T09:20:00Z"},%s]}' \
  "$(evidence_job 10 0 failure 2026-11-27T09:00:00Z 2026-11-27T09:12:00Z 2026-11-27T09:11:00Z)" >"$evidence/jobs-1-1.json"
printf '{"jobs":[%s,%s]}' \
  "$(evidence_job 20 0 success 2026-11-27T11:00:00Z 2026-11-27T11:10:00Z 2026-11-27T11:09:00Z)" \
  "$(evidence_job 21 1 failure 2026-11-27T11:00:00Z 2026-11-27T11:12:00Z 2026-11-27T11:11:00Z)" >"$evidence/jobs-2-1.json"
printf '{"jobs":[%s,%s]}' \
  "$(evidence_job 22 0 success 2026-11-27T11:00:00Z 2026-11-27T11:10:00Z 2026-11-27T11:09:00Z)" \
  "$(evidence_job 23 1 success 2026-11-27T11:30:00Z 2026-11-27T11:42:00Z 2026-11-27T11:41:00Z)" >"$evidence/jobs-2-2.json"
printf '{"jobs":[%s,%s]}' \
  "$(evidence_job 30 0 cancelled 2026-11-27T12:00:00Z 2026-11-27T12:40:00Z 2026-11-27T12:38:00Z)" \
  "$(evidence_job 31 1 success 2026-11-27T12:00:00Z 2026-11-27T12:10:00Z 2026-11-27T12:09:00Z)" >"$evidence/jobs-3-1.json"
for late in 5 6 7; do
  printf '{"jobs":[%s]}' \
    "$(evidence_job "${late}0" 0 success 2026-12-06T09:00:00Z 2026-12-06T09:10:00Z 2026-12-06T09:09:00Z)" >"$evidence/jobs-$late-1.json"
done
printf '{"jobs":[{"id":80,"name":"changes","conclusion":"success","started_at":"2026-12-06T12:00:00Z","completed_at":"2026-12-06T12:01:00Z"}]}' \
  >"$evidence/jobs-8-1.json"
evidence_log 10 "$other" passed
evidence_log 10 "$shortcut" failed
evidence_log 20 "$shortcut" passed
evidence_log 21 "$other" started
evidence_log 21 "$other" failed
evidence_log 22 "$other" failed
evidence_log 23 "$other" passed
evidence_log 31 "$other" passed

expect_evidence() {
  local name="$1" expected="$2"
  CI_WAITING_EVIDENCE_GH="$evidence_gh" CI_WAITING_EVIDENCE_REPO=example/repo FAKE_EVIDENCE="$evidence" \
    CI_WAITING_EVIDENCE_CACHE="$scratch/evidence-cache-$RANDOM" CI_WAITING_EVIDENCE_WORKFLOW="$evidence/ci.yml" \
    CI_WAITING_EVIDENCE_FLAKY="$evidence/flaky-none.md" \
    bash "$root/scripts/ci-waiting-evidence.sh" >"$scratch/evidence-out" 2>&1 || {
    echo "FAIL: $name: the report exited with an error" >&2
    cat "$scratch/evidence-out" >&2
    exit 1
  }
  if ! grep -qF -- "$expected" "$scratch/evidence-out"; then
    echo "FAIL: $name: expected \"$expected\"" >&2
    cat "$scratch/evidence-out" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_evidence "a shortcut test failure fires" "run 1 attempt 1, app (0)"
expect_evidence "a job at the test step's limit fires and names its missing upload" \
  "run 3 attempt 1, app (0): the test step ran 38 minutes, and ui-test-results-shard-0-attempt-1 is missing"
expect_evidence "a job with no log is listed apart, not judged" \
  "Logs GitHub would not serve, so these jobs are not read above:"

printf '{"artifacts":[{"name":"ui-test-results-shard-0-attempt-1"}]}' >"$evidence/artifacts-3.json"
expect_evidence "a job at the limit names its upload" "ui-test-results-shard-0-attempt-1 was uploaded"

expect_evidence "only a finished pull request run that ran the tests after the first measurement counts" \
  "WAITING: 1 of 50."
CI_WAITING_EVIDENCE_REMEASURE_RUNS=1 expect_evidence "enough later pull request runs fire the second measurement" \
  "FIRED: 1 of 1. Run make ci-first-try-report"

# The collector's predicate is the contract for what the kept log can show. A stub `log` records it.
collector_bin="$scratch/collector-bin"
mkdir -p "$collector_bin"
cat >"$collector_bin/log" <<'STUB'
#!/usr/bin/env bash
while (($#)); do
  if [[ "$1" == "--predicate" ]]; then
    printf '%s' "$2" >"$COLLECTOR_PREDICATE_FILE"
  fi
  shift
done
echo "testmanagerd stub line"
STUB
chmod +x "$collector_bin/log"

PATH="$collector_bin:$PATH" COLLECTOR_PREDICATE_FILE="$scratch/collector-predicate" \
  bash "$root/scripts/collect-ui-test-log.sh" "$(date +%s)" "$scratch/collector-kept-log.txt" >"$scratch/collector-out" 2>&1
if ! grep -qF -- "QUARANTINED" "$scratch/collector-predicate"; then
  echo "FAIL: the kept log's predicate does not select the log's quarantine line" >&2
  cat "$scratch/collector-predicate" >&2
  exit 1
fi
echo "PASS: the kept log's predicate selects the log's quarantine line"

# A fresh checkout has no test build folder yet. The runner must create the kept log's folder before it
# writes the start time there. A stub `swift` stands in for the GUI session check, and a held lock skips
# the screen lock, so only the setup runs.
runner_bin="$scratch/runner-bin"
mkdir -p "$runner_bin"
printf '#!/usr/bin/env bash\nexit 0\n' >"$runner_bin/swift"
chmod +x "$runner_bin/swift"

runner_kept_log="$scratch/fresh-checkout/DerivedData-test/ui-test-kept-log.txt.gz"
if ! PATH="$runner_bin:$PATH" UNITERM_UI_LOCK_HELD=1 UNITERM_UI_LOCK_FILE="$scratch/runner.lock" \
  UNITERM_UI_KEPT_LOG="$runner_kept_log" UNITERM_UI_GUARD_STATE="$scratch/runner-guard" \
  UNITERM_UI_GUARD_DAEMONS=/dev/null UNITERM_UI_GUARD_APPS=/dev/null \
  bash "$root/scripts/run-ui-tests.sh" true >"$scratch/runner-out" 2>&1; then
  echo "FAIL: the UI test runner stops in a checkout with no test build folder" >&2
  cat "$scratch/runner-out" >&2
  exit 1
fi
if [[ ! -s "$(dirname "$runner_kept_log")/ui-test-start-time.txt" ]]; then
  echo "FAIL: the UI test runner did not record its start time in a checkout with no test build folder" >&2
  exit 1
fi
echo "PASS: the UI test runner creates the kept log's folder before it records the start time"

# A new worktree must find the main checkout's Ghostty cache. A worktree with its own empty cache
# rebuilds Ghostty and fetches its packages, which fails while a package host is down.
cache_repo="$scratch/ghostty-cache/main"
mkdir -p "$cache_repo/scripts"
cp "$root/scripts/build-ghostty.sh" "$cache_repo/scripts/"
cp "$root/ghostty.pin" "$cache_repo/"
git -C "$cache_repo" init -q
git -C "$cache_repo" -c user.name=test -c user.email=test@example.invalid add .
git -C "$cache_repo" -c user.name=test -c user.email=test@example.invalid commit -qm fixture
git -C "$cache_repo" worktree add -q "$scratch/ghostty-cache/wt" 2>/dev/null
cache_main="$(cd "$cache_repo" && pwd -P)"

expect_cache() {
  local name="$1" want="$2"
  shift 2
  local got
  got="$("$@")" || {
    echo "FAIL: $name: build-ghostty.sh path failed" >&2
    exit 1
  }
  if [[ "$got" != "$want"/artifacts/* ]]; then
    echo "FAIL: $name: expected an artifact under $want, got $got" >&2
    exit 1
  fi
}

expect_cache "a worktree uses the main checkout's cache" "$cache_main/.cache/ghostty" \
  env -u GHOSTTY_CACHE_DIR bash "$scratch/ghostty-cache/wt/scripts/build-ghostty.sh" path
expect_cache "the main checkout uses its own cache" "$cache_main/.cache/ghostty" \
  env -u GHOSTTY_CACHE_DIR bash "$cache_repo/scripts/build-ghostty.sh" path
expect_cache "GHOSTTY_CACHE_DIR names another cache" "$scratch/elsewhere" \
  env GHOSTTY_CACHE_DIR="$scratch/elsewhere" bash "$scratch/ghostty-cache/wt/scripts/build-ghostty.sh" path

no_git="$scratch/ghostty-cache/tarball"
mkdir -p "$no_git/scripts"
cp "$root/scripts/build-ghostty.sh" "$no_git/scripts/"
cp "$root/ghostty.pin" "$no_git/"
no_git_root="$(cd "$no_git" && pwd)"
expect_cache "a copy with no git uses its own root" "$no_git_root/.cache/ghostty" \
  env -u GHOSTTY_CACHE_DIR GIT_CEILING_DIRECTORIES="$scratch" bash "$no_git/scripts/build-ghostty.sh" path
echo "PASS: every worktree of a clone shares the main checkout's Ghostty cache"

# The cleanup script ends test processes that launchd adopted. Each fixture starts in a subshell that
# exits at once, so launchd becomes its parent, as it does when a test process dies with no teardown.
# The fixtures are real processes, so the trap ends any that a failed check leaves behind.
leaked_pids=""
trap 'kill -KILL $leaked_pids $(cat "$scratch/clean/leaked" 2>/dev/null) 2>/dev/null || true
  rm -rf "$scratch"' EXIT

clean_dir="$scratch/clean"
fixture_folder="UnitermKit_ExecTestSupport.bundle/Fixtures"
clean_build="$clean_dir/build"
other_build="$clean_dir/other-build"
mkdir -p "$clean_build/debug/$fixture_folder" "$other_build/debug/$fixture_folder" "$clean_dir/bin"
printf 'sleep 300 while 1;\n' >"$clean_build/debug/$fixture_folder/driver.pl"
printf 'sleep 300 while 1;\n' >"$other_build/debug/$fixture_folder/driver.pl"
mkfifo "$clean_dir/hold"

# A copy of bash named login stands in for the REPL's session root. It waits on a fifo nobody writes,
# so the process stays one process, and its arguments carry the command line the script matches.
cp /bin/bash "$clean_dir/bin/login"
codesign --force --sign - "$clean_dir/bin/login" 2>/dev/null

start_orphan() {
  local pid_file="$clean_dir/pid-$RANDOM" pid attempt

  ( "$@" >/dev/null 2>&1 </dev/null & echo $! >"$pid_file" )
  pid="$(cat "$pid_file")"
  echo "$pid" >>"$clean_dir/leaked"

  for attempt in $(seq 50); do
    if [[ "$(ps -o ppid= -p "$pid" | tr -d ' ')" == 1 ]]; then
      echo "$pid"
      return 0
    fi

    sleep 0.1
  done

  echo "FAIL: launchd never adopted fixture process $pid" >&2
  exit 1
}

start_login() {
  start_orphan "$clean_dir/bin/login" -c 'read -t 300 x <>"$1"; :' "$1" "$clean_dir/hold"
}

run_clean() {
  CLEAN_TEST_PROCESSES_SIGNAL="${clean_signal:-kill}" \
    bash "$root/scripts/clean-test-processes.sh" "$@" >"$scratch/clean-out" 2>&1 || {
    echo "FAIL: the cleanup script failed" >&2
    cat "$scratch/clean-out" >&2
    exit 1
  }
}

expect_state() {
  local name="$1" want="$2" pid="$3" state=gone

  if kill -0 "$pid" 2>/dev/null; then
    state=alive
  fi

  if [[ "$state" != "$want" ]]; then
    echo "FAIL: $name: expected $want, got $state" >&2
    cat "$scratch/clean-out" >&2
    exit 1
  fi
}

wait_gone() {
  local pid="$1" attempt

  for attempt in $(seq 100); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done

  return 1
}

driver="$clean_build/debug/$fixture_folder/driver.pl"
other_driver="$other_build/debug/$fixture_folder/driver.pl"
helper="$root/.build/DerivedData-test/Build/Products/Debug/uniterm.app/Contents/Helpers/uniterm"

driver_pid="$(start_orphan /usr/bin/perl "$driver" ignore-term fixture 0.0)"
stopped_pid="$(start_orphan /usr/bin/perl "$driver" declare fixture 0.0)"
kill -STOP "$stopped_pid"
other_driver_pid="$(start_orphan /usr/bin/perl "$other_driver" ignore-term fixture 0.0)"
repl_pid="$(start_login "$helper 'repl'")"
quoted_repl_pid="$(start_login "-flp nobody /bin/bash -c exec -l '$helper' 'repl'")"
shell_login_pid="$(start_login "-flp nobody exec -l /bin/zsh")"
elsewhere_login_pid="$(start_login "/elsewhere/uniterm.app/Contents/Helpers/uniterm 'repl'")"

# A driver whose host is alive has this shell as its parent, so it is never an orphan.
/usr/bin/perl "$driver" ignore-term fixture 0.0 &
live_driver_pid=$!
leaked_pids="$leaked_pids $live_driver_pid"
disown "$live_driver_pid"

run_clean --dry-run "$clean_build"
expect_state "a dry run leaves a driver" alive "$driver_pid"
expect_state "a dry run leaves a REPL login" alive "$repl_pid"

for listed in "$driver_pid" "$stopped_pid" "$repl_pid" "$quoted_repl_pid"; do
  if ! grep -qE "^orphaned (test process|REPL login): $listed\$" "$scratch/clean-out"; then
    echo "FAIL: a dry run did not list $listed" >&2
    cat "$scratch/clean-out" >&2
    exit 1
  fi
done

for unlisted in "$other_driver_pid" "$live_driver_pid" "$shell_login_pid" "$elsewhere_login_pid"; do
  if grep -qE ": $unlisted\$" "$scratch/clean-out"; then
    echo "FAIL: a dry run listed $unlisted, which is not a test process of this checkout" >&2
    cat "$scratch/clean-out" >&2
    exit 1
  fi
done
echo "PASS: the cleanup lists orphaned exec drivers and REPL logins, and nothing else"

# A refused signal on a root-owned login is reported with the command to run. A stand-in signal
# command refuses, since a real root-owned login cannot be made here.
refusal="$clean_dir/refuse-signal"
printf '#!/usr/bin/env bash\nexit 1\n' >"$refusal"
chmod +x "$refusal"
clean_signal="$refusal" run_clean "$clean_build"
unset clean_signal
expect_state "a refused signal leaves the REPL login" alive "$repl_pid"

if ! grep -qE "sudo kill -CONT.* $repl_pid( |\$)" "$scratch/clean-out" ||
  ! grep -qE "sudo kill -KILL.* $repl_pid( |\$)" "$scratch/clean-out"; then
  echo "FAIL: a refused login was not reported with the sudo command" >&2
  cat "$scratch/clean-out" >&2
  exit 1
fi
echo "PASS: a login the script cannot signal is reported with the command to end it"

run_clean "$clean_build"

for ended in "$driver_pid" "$stopped_pid" "$repl_pid" "$quoted_repl_pid"; do
  if ! wait_gone "$ended"; then
    echo "FAIL: the cleanup left $ended running" >&2
    cat "$scratch/clean-out" >&2
    exit 1
  fi
done

expect_state "a driver under another build folder stays" alive "$other_driver_pid"
expect_state "a driver with a live host stays" alive "$live_driver_pid"
expect_state "a plain shell login stays" alive "$shell_login_pid"
expect_state "a REPL login of another checkout stays" alive "$elsewhere_login_pid"
echo "PASS: the cleanup ends a stopped or ignoring driver and a REPL login, and spares the rest"

# The guard ends a test process's descendants before it exits. A host that stands for the runner
# starts a program linked with the guard, and the program starts a child in a group of its own. The
# host dies with SIGKILL, so the child outlives it unless the guard ends it.
guard_dir="$scratch/guard"
mkdir -p "$guard_dir"
cat >"$guard_dir/main.c" <<'GUARD'
#include <stdio.h>
#include <sys/types.h>
#include <unistd.h>

int main(int argc, char **argv) {
  pid_t child = fork();

  if (child == 0) {
    setpgid(0, 0);
    execl("/bin/sleep", "sleep", "300", (char *)NULL);
    _exit(127);
  }

  FILE *file = fopen(argv[1], "w");

  fprintf(file, "%d\n", (int)child);
  fclose(file);
  sleep(300);

  return 0;
}
GUARD

cc -o "$guard_dir/guarded" "$guard_dir/main.c" \
  "$root/Packages/UnitermKit/Tests/TestProcessGuard/TestProcessGuard.c"

sh -c '"$0" "$1" & echo $! >"$2"; wait' "$guard_dir/guarded" "$guard_dir/child.pid" "$guard_dir/host.pid" \
  >/dev/null 2>&1 &
runner_pid=$!
leaked_pids="$leaked_pids $runner_pid"

for attempt in $(seq 100); do
  [[ -s "$guard_dir/child.pid" && -s "$guard_dir/host.pid" ]] && break
  sleep 0.1
done

guard_child="$(cat "$guard_dir/child.pid")"
guard_host="$(cat "$guard_dir/host.pid")"
leaked_pids="$leaked_pids $guard_child $guard_host"

kill -KILL "$runner_pid"
wait "$runner_pid" 2>/dev/null || true

if ! wait_gone "$guard_host"; then
  echo "FAIL: a test process outlived its runner" >&2
  exit 1
fi

if ! wait_gone "$guard_child"; then
  echo "FAIL: a test process's child outlived the guard's exit" >&2
  exit 1
fi
echo "PASS: the test process guard ends the process's descendants before it exits"

# The UI run guard decides from a record, the running daemons, the running apps, and the boot time.
# Each case replaces all four with fixtures, and clears CI's own variables, which turn the guard off.
guard_dir="$scratch/ui-guard"
mkdir -p "$guard_dir"

run_guard() {
  local command="$1" daemons="$2" apps="$3" run_start="${4:-}"
  printf '%b' "$daemons" >"$guard_dir/daemons"
  printf '%b' "$apps" >"$guard_dir/apps"
  env -u CI -u GITHUB_ACTIONS \
    UNITERM_UI_GUARD_STATE="$guard_dir/record" \
    UNITERM_UI_GUARD_DAEMONS="$guard_dir/daemons" \
    UNITERM_UI_GUARD_APPS="$guard_dir/apps" \
    UNITERM_UI_GUARD_BOOT=1000 \
    UNITERM_UI_GUARD_NOW="${guard_now:-5000}" \
    UI_NEW_DAEMON_OK="${guard_ok:-}" \
    bash "$root/scripts/ui-run-daemon-guard.sh" "$command" $run_start >"$guard_dir/out" 2>&1
}

expect_guard() {
  local name="$1" expected="$2" daemons="$3" apps="$4" status=0
  run_guard check "$daemons" "$apps" || status=$?
  if [[ "$status" != "$expected" ]]; then
    echo "FAIL: ui guard: $name: expected exit $expected, got $status" >&2
    cat "$guard_dir/out" >&2
    exit 1
  fi
}

old_finder='1500\t101\tFinder\n'
new_app='4500\t202\tTextEdit\n'
daemon_a='77\tThu Dec 10 00:16:22 2026\n'
daemon_b='88\tThu Dec 10 09:00:00 2026\n'

expect_record() {
  local name="$1" expected="$2"
  if [[ "$(cat "$guard_dir/record")" != "$expected" ]]; then
    echo "FAIL: ui guard: $name" >&2
    cat "$guard_dir/record" >&2
    exit 1
  fi
}

rm -f "$guard_dir/record"
expect_guard "no record, even with a daemon running" 3 "$daemon_a" "$old_finder"
grep -q "Finder (pid 101)" "$guard_dir/out" || {
  echo "FAIL: ui guard: the refusal does not name Finder" >&2
  exit 1
}
expect_record "the first refusal writes a record that holds its bound" $'\n\n5000\n5000'
guard_now=6000 expect_guard "an app reopened after the first refusal passes" 0 "$daemon_a" '5500\t103\tFinder\n'
guard_now=6000 expect_guard "an app from before the first refusal is still named" 3 "$daemon_a" "$old_finder"
rm -f "$guard_dir/record"
expect_guard "no record, no app open" 0 "$daemon_a" ''

printf '77\nThu Dec 10 00:16:22 2026\n4000\n\n' >"$guard_dir/record"
expect_guard "the same daemon, nothing stale" 0 "$daemon_a" "$old_finder$new_app"
expect_guard "a reused pid with another start" 3 '77\tThu Dec 10 09:00:00 2026\n' "$old_finder"
expect_guard "a new daemon, an app from before the last run" 3 "$daemon_b" "$old_finder$new_app"
grep -q "TextEdit" "$guard_dir/out" && {
  echo "FAIL: ui guard: an app opened after the last run was named" >&2
  exit 1
}
expect_guard "no daemon, an app from before the last run" 3 '' "$old_finder"
expect_guard "a new daemon, only apps opened since" 0 "$daemon_b" "$new_app"
guard_ok=1 expect_guard "a new daemon, the risk accepted" 0 '' "$old_finder"
grep -q "may crash" "$guard_dir/out" || {
  echo "FAIL: ui guard: an accepted risk printed no warning" >&2
  exit 1
}

printf '77\nThu Dec 10 00:16:22 2026\n4000\n2000\n' >"$guard_dir/record"
expect_guard "the same daemon, an app from before the stale time" 3 "$daemon_a" "$old_finder$new_app"
expect_guard "the same daemon, only apps opened after the stale time" 0 "$daemon_a" "$new_app"

printf '77\nThu Dec 10 00:16:22 2026\n900\n800\n' >"$guard_dir/record"
expect_guard "a record from before the boot" 0 '' "$old_finder"

rm -f "$guard_dir/record"
guard_now=6000 run_guard record "$daemon_a" '' 5500
expect_record "the first record marks every app from before its run stale" \
  $'77\nThu Dec 10 00:16:22 2026\n6000\n5500'

guard_now=7000 run_guard record "$daemon_a" '' 6500
expect_record "a run under the same daemon keeps the stale time" $'77\nThu Dec 10 00:16:22 2026\n7000\n5500'

guard_now=8000 run_guard record "$daemon_b" '' 7500
expect_record "a run under a new daemon makes the last run's end the stale time" \
  $'88\nThu Dec 10 09:00:00 2026\n8000\n7000'

guard_now=9000 run_guard record '' '' 8500
expect_record "a run that ends with no daemon keeps the last one and moves the end" \
  $'88\nThu Dec 10 09:00:00 2026\n9000\n7000'

printf '77\nThu Dec 10 00:16:22 2026\n900\n800\n' >"$guard_dir/record"
guard_now=9500 run_guard record "$daemon_b" '' 9400
expect_record "the first run after a boot leaves nothing stale" $'88\nThu Dec 10 09:00:00 2026\n9500'

status=0
CI=true UNITERM_UI_GUARD_STATE="$guard_dir/record" UNITERM_UI_GUARD_DAEMONS=/dev/null \
  UNITERM_UI_GUARD_APPS=<(printf '1500\t101\tFinder\n') \
  bash "$root/scripts/ui-run-daemon-guard.sh" check >/dev/null 2>&1 || status=$?
if [[ "$status" != 0 ]]; then
  echo "FAIL: ui guard: CI did not skip the guard" >&2
  exit 1
fi
echo "PASS: the UI run guard stops a run that would reach an app holding an older daemon's session"

# The clean-run counter reads commits, comparisons, runs, jobs, and logs through gh. A fake answers
# from fixture files. The entry has two tests and N 1, so three clean runs fire it.
counter="$scratch/counter"
mkdir -p "$counter"
counter_gh="$counter/gh"
cat >"$counter_gh" <<'FAKE'
#!/usr/bin/env bash
path="${2#repos/example/repo/}"
case "$path" in
  commits\?*) file=commits.json ;;
  compare/*) file="compare-${path##*...}.json" ;;
  actions/workflows/ci.yml/runs\?*) file=runs.json ;;
  actions/runs/*/attempts/*/jobs\?*)
    run="${path#actions/runs/}"
    file="jobs-${run%%/*}-$(sed -E 's|.*/attempts/([0-9]+)/.*|\1|' <<<"$path").json"
    ;;
  actions/jobs/*/logs) job="${path#actions/jobs/}"; file="log-${job%%/*}.txt" ;;
  *) exit 2 ;;
esac
[[ -f "$FAKE_COUNTER/$file" ]] || exit 1
cat "$FAKE_COUNTER/$file"
FAKE
chmod +x "$counter_gh"

cat >"$counter/flaky.md" <<'FLAKY'
# Flaky Tests

## Potential

### `FooTests.testA` and `FooTests.testB`, a fixture

- Count: `FooTests.testA` and `FooTests.testB` since "Fix the fixture
  flake", N 1.

## Fixed
FLAKY

printf '[{"sha":"fix1","commit":{"message":"Fix the fixture flake\\n\\nBody.","committer":{"date":"2026-12-01T00:00:00Z"}}},{"sha":"other","commit":{"message":"Something else","committer":{"date":"2026-11-30T00:00:00Z"}}}]' \
  >"$counter/commits.json"
printf '{"status":"diverged"}' >"$counter/compare-old.json"
printf '{"status":"ahead"}' >"$counter/compare-new.json"

counter_run() {
  printf '{"id":%s,"run_attempt":%s,"head_sha":"%s","created_at":"2026-12-02T00:00:00Z"}' "$1" "$2" "$3"
}

counter_jobs() {
  local run="$1" attempt="$2" job="$3" carried="${4:-$2}" minute="$5"
  printf '{"jobs":[{"id":%s,"name":"package","conclusion":"failure","status":"completed","run_attempt":%s,"completed_at":"2026-12-02T00:%s:00Z"}]}' \
    "$job" "$carried" "$minute" >"$counter/jobs-$run-$attempt.json"
}

counter_log() {
  local job="$1"
  shift
  local line
  for line in "$@"; do
    printf "2026-12-02T00:00:00.0Z Test Case '-[FooModule.%s]' %s.\n" "${line% *}" "${line##* }" >>"$counter/log-$job.txt"
  done
}

# Run 1's head lacks the fix, so its failure is not counted. Run 2 is clean. Run 3 fails testA and
# starts over. Run 4 is clean. Run 5 started only testA, a partial start. Run 6 is clean, and
# another class's same-named failure is ignored. Run 7's log is gone. Its rerun carried the job, so
# the second attempt judges nothing. Run 8 is the third clean run since run 3.
counter_jobs 1 1 101 1 01
counter_log 101 "FooTests testA failed" "FooTests testB passed"
counter_jobs 2 1 201 1 02
counter_log 201 "FooTests testA started" "FooTests testA passed" "FooTests testB passed"
counter_jobs 3 1 301 1 03
counter_log 301 "FooTests testA failed" "FooTests testB passed"
counter_jobs 4 1 401 1 04
counter_log 401 "FooTests testA passed" "FooTests testB passed"
counter_jobs 5 1 501 1 05
counter_log 501 "FooTests testA passed"
counter_jobs 6 1 601 1 06
counter_log 601 "FooTests testA passed" "FooTests testB passed" "BarTests testA failed"
counter_jobs 7 1 701 1 07
counter_jobs 7 2 701 1 08
counter_jobs 8 1 801 1 09
counter_log 801 "FooTests testA passed" "FooTests testB passed"
counter_jobs 9 1 901 1 10
counter_log 901 "FooTests testA passed" "FooTests testB started"

counter_runs() {
  local runs="$1" out="" spec
  for spec in $runs; do
    out+="${out:+,}$(counter_run "${spec%%:*}" "$(cut -d: -f2 <<<"$spec")" "${spec##*:}")"
  done
  printf '{"workflow_runs":[%s]}' "$out" >"$counter/runs.json"
}

expect_counter() {
  local name="$1" expected="$2"
  FAKE_COUNTER="$counter" python3 "$root/scripts/flaky-clean-runs.py" --gh "$counter_gh" --repo example/repo \
    --cache "$scratch/counter-cache-$RANDOM" --flaky "$counter/flaky.md" >"$counter/out" 2>&1 || {
    echo "FAIL: counter: $name: it exited with an error" >&2
    cat "$counter/out" >&2
    exit 1
  }
  if ! grep -qF -- "$expected" "$counter/out"; then
    echo "FAIL: counter: $name: expected \"$expected\"" >&2
    cat "$counter/out" >&2
    exit 1
  fi
}

counter_runs "1:1:old 2:1:new 3:1:new 4:1:new 5:1:new 6:1:new 7:2:new 8:1:new"
expect_counter "three clean runs since the last failure fire N 1" "FIRED: 3 of 3 consecutive clean runs"
expect_counter "a failure is listed for reading" "read whether it belongs to this entry: run 3 attempt 1: a test failed"
expect_counter "a log GitHub would not serve is listed" "log GitHub would not serve: run 7 attempt 1, package"
grep -qF "run 1 attempt 1" "$counter/out" && {
  echo "FAIL: counter: a head without the fix was judged" >&2
  exit 1
}
grep -qF "run 7 attempt 2" "$counter/out" && {
  echo "FAIL: counter: a job a rerun carried was judged again" >&2
  exit 1
}

counter_runs "2:1:new 3:1:new 4:1:new 6:1:new 8:1:new 9:1:new"
expect_counter "a test cut off breaks the streak" "WAITING: 0 of 3 consecutive clean runs"
expect_counter "a cut-off test is listed" "run 9 attempt 1: a test started and never finished"

sed -i.bak 's/Fix the fixture/Fix a missing/' "$counter/flaky.md"
expect_counter "an entry whose fix is not on main yet waits for it" 'WAITING: its fix "Fix a missing flake" is not on main yet'

mv "$counter/flaky.md.bak" "$counter/flaky.md"
printf '[{"sha":"fix1","commit":{"message":"Fix the fixture flake","committer":{"date":"2026-12-01T00:00:00Z"}}},{"sha":"fix2","commit":{"message":"Fix the fixture flake","committer":{"date":"2026-12-01T01:00:00Z"}}}]' \
  >"$counter/commits.json"
status=0
FAKE_COUNTER="$counter" python3 "$root/scripts/flaky-clean-runs.py" --gh "$counter_gh" --repo example/repo \
  --cache "$scratch/counter-cache-twice" --flaky "$counter/flaky.md" >"$counter/out" 2>&1 || status=$?
if [[ "$status" == 0 ]] || ! grep -qF "matches 2 commits on main" "$counter/out"; then
  echo "FAIL: counter: a fix subject that matches two commits did not fail loudly" >&2
  cat "$counter/out" >&2
  exit 1
fi
echo "PASS: the clean-run counter keeps each flaky entry's streak by the rule"
