#!/usr/bin/env bash
set -euo pipefail

# Real Git history exercises the test selection and the final status gate, not GitHub's scheduler.
root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'chmod -R u+w "$scratch" 2>/dev/null; rm -rf "$scratch"' EXIT

# The UI runner's fixtures keep their record of reached apps here, so the user's real record neither
# refuses them nor takes their entries.
export UNITERM_UI_RECORD_DIR="$scratch/ui-run-record"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR

# CI runs this from make with variables on its command line, which the fixtures' own make runs must not
# take as theirs.
unset MAKEFLAGS MFLAGS MAKELEVEL MAKEOVERRIDES
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null

# The test selection runs against a copy of this tree, so each case changes real files and reads the
# real targets, classes, and recipes. Every case selects the change twice, as `make test-changed` does
# from the working tree and as CI does from a commit, and holds the two to the same answer.
sel="$scratch/select"
mkdir -p "$sel"
(cd "$root" && git ls-files -coz --exclude-standard | while IFS= read -r -d '' path; do
  if [[ "$path" != .claude/* && (-e "$path" || -L "$path") ]]; then
    printf '%s\0' "$path"
  fi
done | xargs -0 tar -cf -) | tar -xf - -C "$sel"
git init --quiet "$sel"
git -C "$sel" config user.name "CI fixture"
git -C "$sel" config user.email "ci-fixture@example.invalid"
git -C "$sel" config commit.gpgsign false
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Base"
sel_base="$(git -C "$sel" rev-parse HEAD)"

# What a plan selects, as {package, ui}: "all", or the sorted names.
ci_selected='
  def names: [.[] | split(" ")[] | select(. != "")] | unique;
  { package: (((if $plan.package then $package.include else [] end) + (if $plan.app then $app.include else [] end)) as $jobs
      | if ($plan.package or $plan.app) | not then []
        elif any($jobs[]; .tests == "shard") then "all"
        else [$jobs[] | .targets] | names end),
    ui: (if $plan.app | not then []
      elif any($app.include[]; .classes == "") then "all"
      else [$app.include[].classes] | names end),
    checks: ([((if $plan.package then $package.include else [] end) + (if $plan.app then $app.include else [] end))[]
        | .checks_before, .checks_after] + $elsewhere | names) }'
local_selected='{ package: (if .package_all then "all" else .package end), ui: (if .ui_all then "all" else .ui end),
  checks: (.checks | unique) }'

sel_reset() {
  git -C "$sel" reset --quiet --hard "$sel_base"
  git -C "$sel" clean --quiet -fd
}

output_of() {
  sed -n "s/^$1=//p" "$sel.output"
}

# Plans a CI run of the commit at HEAD. Arguments override the pull request's environment.
ci_plan() {
  : >"$sel.output"
  env -u GITHUB_STEP_SUMMARY CI_SELECT_ROOT="$sel" GITHUB_EVENT_NAME=pull_request BASE_SHA="$sel_base" \
    HEAD_SHA="$(git -C "$sel" rev-parse HEAD)" PR_NUMBER= PR_LABELS= SWIFTPM_HIT=true GHOSTTY_HIT=true \
    GITHUB_OUTPUT="$sel.output" "$@" python3 "$root/scripts/ci-select.py" ci >"$sel.log" 2>&1
}

select_fail() {
  echo "FAIL: $1" >&2
  cat "$sel.log" "$sel.local" 2>/dev/null >&2
  exit 1
}

# Arguments: a name, a shell command that changes the copy, and a jq filter that must hold of the local
# selection.
select_case() {
  local name="$1" change="$2" filter="$3" from_local from_ci
  sel_reset
  (cd "$sel" && eval "$change")
  CI_SELECT_ROOT="$sel" python3 "$root/scripts/ci-select.py" local --dry-run --json "$sel.json" \
    >"$sel.local" 2>&1 || select_fail "$name: the local plan failed"
  jq -e "$filter" "$sel.json" >/dev/null || select_fail "$name: the selection does not satisfy $filter: $(cat "$sel.json")"

  git -C "$sel" add -A
  git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Change"
  ci_plan || select_fail "$name: the CI plan failed"
  from_local="$(jq -cS "$local_selected" "$sel.json")"
  from_ci="$(jq -ncS --argjson plan "$(output_of plan)" --argjson package "$(output_of package_matrix)" \
    --argjson app "$(output_of app_matrix)" \
    --argjson elsewhere "$(sed -nE 's/^(ghostty|swiftpm)_checks_[a-z]*=//p' "$sel.output" | jq -Rsc 'split("\n")')" \
    "$ci_selected")"
  [[ "$from_local" == "$from_ci" ]] || select_fail "$name: locally $from_local, and in CI $from_ci"
  echo "PASS: $name"
}

# Holds a jq filter to the outputs of the CI plan select_case just made.
expect_plan() {
  local name="$1" filter="$2"
  jq -ne --argjson plan "$(output_of plan)" --argjson package "$(output_of package_matrix)" \
    --argjson app "$(output_of app_matrix)" --arg ghostty_before "$(output_of ghostty_checks_before)" "$filter" \
    >/dev/null || select_fail "$name: the plan does not satisfy $filter: $(cat "$sel.output")"
  echo "PASS: $name"
}

swift_change() {
  printf '\n// changed\n' >>"$1"
}

other_change() {
  printf '\n# changed\n' >>"$1"
}

nothing='.package == [] and .ui == [] and (.package_all | not) and (.ui_all | not)'
all='.package_all and .ui_all'
tests=Packages/UnitermKit/Tests

# The kinds of change that the last merged pull requests made.
select_case "Markdown under spec/ or at the root runs nothing" \
  'other_change README.md; other_change spec/proposals/queue.md' "$nothing and .checks == []"
expect_plan "a documentation change starts no macOS job" \
  '$plan.package == false and $plan.app == false and $plan.swiftpm == false and $plan.ghostty_offline == false'

select_case "package tests alone run their dependents and no UI job" \
  "swift_change \$(ls $tests/AtomicFileTests/*.swift | head -1); other_change README.md" \
  '.package == ["AtomicFileTests"] and .ui == [] and (.ui_all | not)'
expect_plan "a package test change starts one package job, marked as a subset" \
  '$plan.app == false and ($package.include | length) == 1 and $package.include[0].label == "0, subset"
    and $package.include[0].tests == "planned" and ($plan.full | not)'

select_case "a test support target runs every test target that depends on it" \
  "swift_change \$(ls $tests/TerminalTestSupport/*.swift | head -1)" \
  '.package == ["ReplAppletTests","TerminalSurfaceTests"] and .ui == []'

select_case "UI test class files alone run those classes and no package test" \
  'swift_change UITests/TabsUITests.swift' '.ui == ["TabsUITests"] and .package == [] and (.package_all | not)'
expect_plan "a UI class change starts one UI job" \
  '$plan.package == false and ($app.include | length) == 1 and $app.include[0].classes == "TabsUITests"'

select_case "a CI script that runs no test adds none" \
  'other_change scripts/ci-result.sh; other_change scripts/check-ui-wheel.sh; other_change scripts/test-ci.sh' \
  "$nothing and (.checks | index(\"test-ci\"))"
expect_plan "a due macOS check with no test job gets a job of its own" \
  '$plan.package and ($package.include | length) == 1 and $package.include[0].tests == ""
    and ($package.include[0].checks_before | contains("test-ci")) and ($plan.app | not)'

select_case "tests and CI files together run a subset" \
  "other_change scripts/ci-result.sh; swift_change \$(ls $tests/ThemeTests/*.swift | head -1); swift_change UITests/TabsUITests.swift" \
  '.package == ["ThemeTests"] and .ui == ["TabsUITests"]'
expect_plan "a small package and UI selection shares one UI job" \
  '($plan.package | not) and ($app.include | length) == 1 and $app.include[0].targets == "ThemeTests"
    and $app.include[0].label == "0, package, subset" and ($app.include[0].checks_before | contains("fmt-check"))'

select_case "a full selection runs everything" 'swift_change Packages/UnitermKit/Package.swift; other_change README.md' "$all"
expect_plan "a full selection starts two package jobs and three shards, with no subset mark" \
  '$plan.full and ([$package.include[].label] == ["0","1"]) and ([$app.include[].label] == ["0","1","2"])
    and $plan.ghostty_offline == false'

# A package source change runs its own target's tests and those of every target that depends on it. For
# UI tests, scripts/ui-test-map.txt names the classes of each source.
sources=Packages/UnitermKit/Sources
select_case "a change inside one module runs its tests and its dependents' tests" \
  "swift_change \$(ls $sources/TableData/*.swift | head -1)" \
  '.package == ["AppletCatalogTests","DataViewerAppletTests","TableDataTests","WindowKitTests"]
    and (.ui | index("DataViewerUITests")) and (.ui_all | not) and (.package_all | not)'
expect_plan "a source change runs a subset of the package tests and of the UI classes" \
  '($plan.full | not) and all($package.include[]; .tests == "planned" and (.label | endswith("subset")))
    and ($app.include | length) == 1 and ($app.include[0].classes | contains("DataViewerUITests"))
    and ($app.include[0].label | endswith("subset"))'
select_case "a module many targets depend on runs them all" \
  "swift_change \$(ls $sources/WindowKit/*.swift | head -1)" \
  '(.package | length) == 18 and (.package | index("WindowKitTests")) and (.package_all | not)'
select_case "a change to the window layer runs the window feature classes and the smoke set" \
  "swift_change \$(ls $sources/WindowKit/*.swift | head -1)" \
  '(.ui_all | not) and ([.ui[]] as $ui
    | ["MarkerUITests","PaneInspectorUITests","MenuBarUITests","StatusBarUITests","TabsUITests",
      "PaneTreeUITests","WindowsUITests","WindowSlotUITests","LayoutUITests","CommandPaletteUITests"]
    | all(. as $class | $ui | index($class)))'
expect_plan "a wide UI selection starts more than one UI job" \
  '($app.include | length) > 1 and all($app.include[]; .classes != "" and (.label | endswith("subset")))'
select_case "a change to a test hook runs the classes that drive it" 'swift_change App/BrowserTestHook.swift' \
  '(.ui | index("BrowserFullscreenUITests")) and (.ui_all | not) and .package_all'
select_case "an example a UI test reads by path runs that class" \
  'other_change examples/presenter/presenter.janet' \
  '.ui == ["PresentationUITests"] and .package == ["ScriptRuntimeTests"]'
select_case "a change to the inspector runs its tests and never names the smoke tests" \
  "swift_change $sources/BrowserInspector/AdapterRevision.swift" \
  '(.package | index("BrowserInspectorTests")) and (.package | index("BrowserInspectorSmokeTests") | not)'
select_case "a file a test reads by path runs that test, beyond the target graph" \
  "other_change $sources/BrowserApplet/Resources/starter-list-meta.json" \
  '.package == ["AppletCatalogTests","BrowserAppletTests","EasyListConversionTests","ScriptRuntimeTests",
    "TextViewerAppletTests","WindowKitTests"]'
select_case "a support target's read by path runs the tests that depend on it" \
  'echo x >Support/ghostty-bin/added' '.package == ["ReplAppletTests","TerminalSurfaceTests"] and .ui_all'
select_case "a file in no target with a declared reader runs only that reader" \
  'other_change App/Info.plist' \
  '.package == ["AppletCatalogTests"] and (.ui_all | not) and (.ui | index("LaunchServicesOpenUITests"))'
select_case "a file in no target with no declared reader runs every package test" \
  "swift_change App/AppDelegate.swift" \
  '.package_all and (.ui_all | not) and (.ui | index("LaunchServicesOpenUITests"))'
select_case "a new file beside the module folders runs every package test" \
  "echo x >$sources/added.swift" "$all"
select_case "a module that no test reaches runs every package test" \
  "swift_change $sources/EasyListTool/main.swift" "$all"

select_case "a wide package test change runs most test targets" \
  "for support in AppletTestSupport SourceTestSupport TableTestSupport FileWatchingTestSupport; do swift_change \$(ls $tests/\$support/*.swift | head -1); done" \
  '(.package | length) * 2 > 55 and .ui == []'
expect_plan "a selection longer than one job's time takes two package jobs" \
  '($package.include | length) == 2 and ([$package.include[].label] == ["0, subset", "1, subset"])
    and all($package.include[]; .tests == "planned" and .targets != "")
    and ([$package.include[].targets | split(" ")[]] | (unique | length) == length)'

select_case "a helper many classes use takes more than one UI job by their recorded times" \
  'swift_change UITests/BrowserFixtureServer.swift' '(.ui | length) > 3 and (.ui_all | not)'
expect_plan "the UI jobs of a selection split its classes, and never outnumber three" \
  '($app.include | length) <= 3 and ([$app.include[].shards] | unique) == [$app.include | length]'

select_case "a change to a constructor every test process runs, runs every package test" \
  "other_change $tests/TestProcessGuard/TestProcessGuard.c" '.package_all and .ui == []'
select_case "a change to a constructor in an Objective-C support target runs every package test" \
  "other_change $tests/TestWindowAnimations/TestWindowAnimations.m" '.package_all and .ui == []'
select_case "a change to the smoke tests builds the test bundle" \
  "swift_change \$(ls $tests/BrowserInspectorSmokeTests/*.swift | head -1)" \
  '.package == ["BrowserInspectorTests"] and .ui == []'

# The helper sandbox check follows each helper's imports, in any form, and the tests it runs.
select_case "a deleted helper sandbox test runs the helper sandbox check" \
  "rm $tests/LookupServingTests/LookupHelperSandboxTests.swift" '.checks | index("test-helper-sandbox")'

# Each case below starts from a changed base, so the change under test is the only one.
rebase_sel() {
  sel_reset
  (cd "$sel" && eval "$1")
  git -C "$sel" add -A
  git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Another base"
  sel_base="$(git -C "$sel" rev-parse HEAD)"
}
true_base="$sel_base"

rebase_sel 'python3 - <<\PY
import re
path = "Helpers/ImageDecoder/main.swift"
text = open(path).read()
changed = re.sub(r"^import ImageDecoding$", "@preconcurrency internal import ImageDecoding", text, flags=re.M)
assert changed != text
open(path, "w").write(changed)
PY'
select_case "a helper's import with an attribute and an access level still counts" \
  "swift_change \$(ls Packages/UnitermKit/Sources/ImageDecoding/*.swift | head -1)" '.checks | index("test-helper-sandbox")'
sel_base="$true_base"
rebase_sel 'printf "import\n  Foundation\n" >>Helpers/ImageDecoder/main.swift'
select_case "a helper import that cannot be read makes the sandbox check due" \
  'other_change README.md' '.checks | index("test-helper-sandbox")'
sel_base="$true_base"

rebase_sel 'printf "}\n" >>UITests/TabsUITests.swift'
select_case "an unreadable UITests file that did not change still runs every class" \
  "other_change $tests/ExecTestSupport/Fixtures/driver.pl" '.ui_all'
sel_base="$true_base"

rebase_sel "printf '\\n__attribute__((constructor)) static void zz_at_load(void) {}\\n' >>Packages/UnitermKit/Sources/CLookupSandbox/sandbox.c"
select_case "a source module whose code runs as the bundle loads runs every package test" \
  "other_change Packages/UnitermKit/Sources/CLookupSandbox/include/CLookupSandbox.h" '.package_all'
sel_base="$true_base"

# The package jobs split by recorded time alone, so targets with log store classes can land in both.
# Two of them are made long, so a refresh of the recorded times cannot move them.
rebase_sel 'printf "BrowserAppletTests 5000\nScriptHostTests 4000\n" >>scripts/package-test-times.txt'
select_case "a selection of the targets that hold log store classes" \
  "for target in BrowserAppletTests BrowserModelTests ScriptHostTests; do swift_change \$(ls $tests/\$target/*.swift | head -1); done" \
  '.package == ["BrowserAppletTests","BrowserModelTests","ScriptHostTests"] and .ui == []'
expect_plan "a two-job selection splits by time, with log store classes in both jobs" \
  '[$package.include[].targets] == ["BrowserAppletTests","BrowserModelTests ScriptHostTests"]'
split_targets="$(output_of package_matrix | jq -r '.include[].targets')"
sel_base="$true_base"

# The rule for a source change, on a small map of its own, so the real entries can change without
# breaking these cases. StatusKit is used by every applet, AtomicFile by six of them, BrowserInspector
# by the browser and the text viewer, and ImageDecoding by none, only by its helper.
plant_map() {
  printf '%s\n' '@smoke: TabsUITests' 'StatusKit: StatusBarUITests' 'AtomicFile: LayoutUITests' \
    'BrowserInspector: BrowserRemoteUITests' 'BrowserApplet: BrowserUITests' \
    'TextViewerApplet: TextViewerUITests' 'CanvasApplet: CanvasUITests' 'MapViewerApplet: MapViewerUITests' \
    'ReplApplet: ReplUITests' 'TerminalApplet: TerminalUITests' 'ImageDecoding: -' 'WindowKit: -' \
    'Helpers/ImageDecoder: ImageViewerUITests' "$@" >scripts/ui-test-map.txt
}
rebase_sel 'plant_map'
select_case "a module every applet uses runs its own entry and the smoke set" \
  "swift_change \$(ls $sources/StatusKit/*.swift | head -1)" '.ui == ["StatusBarUITests","TabsUITests"]'
select_case "a module of several applets runs its entry and each of theirs, not the smoke set" \
  "swift_change \$(ls $sources/AtomicFile/*.swift | head -1)" \
  '.ui == ["BrowserUITests","CanvasUITests","LayoutUITests","MapViewerUITests","ReplUITests",
    "TerminalUITests","TextViewerUITests"]'
select_case "a module of a few applets runs its entry and each of theirs" \
  "swift_change $sources/BrowserInspector/AdapterRevision.swift" \
  '.ui == ["BrowserRemoteUITests","BrowserUITests","TextViewerUITests"]'
select_case "a module only a helper is built from runs that helper's entry" \
  "swift_change \$(ls $sources/ImageDecoding/*.swift | head -1)" '.ui == ["ImageViewerUITests"]'
select_case "a helper's own file runs its entry and its sandbox check" \
  'swift_change Helpers/ImageDecoder/main.swift' \
  '.ui == ["ImageViewerUITests"] and (.checks | index("test-helper-sandbox"))'
select_case "a source target with no entry runs every UI class" \
  "swift_change \$(ls $sources/TableData/*.swift | head -1)" '.ui_all'
select_case "an entry that names no class anywhere runs every UI class" \
  "swift_change \$(ls $sources/WindowKit/*.swift | head -1)" '.ui_all'
select_case "a new file of the app with no entry runs every UI class" 'echo x >App/Zz.swift' '.ui_all'
select_case "a change to the map runs everything" 'other_change scripts/ui-test-map.txt' "$all"
sel_base="$true_base"

# The map's own entry for the inspector does not name the class, so only the declared read selects it.
rebase_sel 'printf "%s\n" "@smoke: TabsUITests" "BrowserInspector: BrowserBlockingUITests" \
  "BrowserApplet: BrowserUITests" "TextViewerApplet: TextViewerUITests" >scripts/ui-test-map.txt'
select_case "a resource a UI test reads by path runs that class, whatever the map says" \
  "other_change $sources/BrowserInspector/Resources/webkit-compatibility.json" \
  '.ui == ["BrowserBlockingUITests","BrowserRemoteUITests","BrowserUITests","TextViewerUITests"]'
sel_base="$true_base"

rebase_sel 'printf "import\n  Foundation\n" >>Helpers/ImageDecoder/main.swift; plant_map'
select_case "a helper import that cannot be read runs every UI class" \
  "swift_change \$(ls $sources/ImageDecoding/*.swift | head -1)" '.ui_all'
sel_base="$true_base"

rebase_sel 'printf "import EasyListTool\n" >>Helpers/ImageDecoder/main.swift; plant_map "EasyListTool: -"'
select_case "a target the app does not link runs the classes of a helper built from it" \
  "swift_change $sources/EasyListTool/main.swift" '.ui == ["ImageViewerUITests"] and (.ui_all | not)'
sel_base="$true_base"

for broken in 'echo "not an entry" >>scripts/ui-test-map.txt' 'rm scripts/ui-test-map.txt' \
  'plant_map "TableData: ZzUITests"' 'plant_map "TableData: @zz"' 'plant_map "AtomicFile: TabsUITests"'; do
  rebase_sel "plant_map; $broken"
  select_case "a map that cannot be trusted runs every UI class ($broken)" \
    "swift_change \$(ls $sources/AtomicFile/*.swift | head -1)" '.ui_all'
  sel_base="$true_base"
done

# Only a module that every applet uses, or all but one, takes the smoke set in place of the applets'
# entries. The count comes from the targets, so it is held on a small graph of ten applets.
if ! python3 -B - "$root/scripts/ci-select.py" >"$scratch/log" 2>&1 <<'PY'; then
import importlib.util, sys, types
spec = importlib.util.spec_from_file_location("ci_select", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
applets = [f"{letter}Applet" for letter in "ABCDEFGHIJ"]
ui_map = module.UIMap.__new__(module.UIMap)
ui_map.problem = ""
ui_map.entries = {"@smoke": {"Smoke"}, "Used": {"Own"}, **{name: {name} for name in applets}}
for served, wanted in ((10, {"Own", "Smoke"}), (9, {"Own", "Smoke"}), (8, {"Own", *applets[:8]})):
    layout = types.SimpleNamespace(
        targets={name: None for name in [*applets, "Used"]}, helpers={}, unread_import="", app_linked={"Used"},
        reach={name: {name, "Used"} if name in applets[:served] else {name} for name in applets},
        owner=lambda path: "Used",
    )
    found, why = ui_map.classes(layout, f"{module.PACKAGE}/Sources/Used/x.swift")
    assert set(found) == wanted, (served, found, why)
PY
  echo "FAIL: the smoke set does not stand in for the applets at all but one of them" >&2
  cat "$scratch/log" >&2
  exit 1
fi
echo "PASS: only a module that every applet, or all but one, uses takes the smoke set for their entries"

# A changed UITests file that declares what the plan cannot name runs every class. Each form is added
# to a helper that one class then calls.
helper=UITests/ZzHelper.swift
rebase_sel "printf 'import XCTest\n\nfinal class AaaUITests: UnitermUITestCase {\n  func testA() {\n    zzHelper()\n    _ = zzSecond + 1 <~> 2\n    zzTwo()\n    zzAttribute()\n    _ = app.zzCenter\n  }\n}\n' >UITests/AaaUITests.swift; printf 'import XCTest\n\nlet zzUnused = 0\n' >$helper"
declares() {
  printf 'import XCTest\n\n%s\n' "$1" >"$helper"
}
select_case "a leaf class extended in another file selects it" \
  "declares 'extension AaaUITests {
  func zzHelper() {}
}'" '.ui == ["AaaUITests"]'
select_case "a one-line extension selects its users" \
  "declares 'extension XCUIElement { var zzCenter: Int { 1 } }'" '.ui == ["AaaUITests"]'
select_case "a second name of one declaration selects its users" \
  "declares 'let zzFirst = 1, zzSecond = 2'" '.ui == ["AaaUITests"]'
select_case "a declaration after an attribute with parentheses selects its users" \
  "declares '@available(*, deprecated, message: String(\"x\")) func zzAttribute() {}'" '.ui == ["AaaUITests"]'
select_case "two functions on one line select their users" \
  "declares 'func zzOne() {}; func zzTwo() {}'" '.ui == ["AaaUITests"]'
select_case "a regex literal holding a brace is read, and does not run every class" \
  "declares 'let zzSecond = /\\{/'" '.ui == ["AaaUITests"]'
select_case "an operator function runs every class" \
  "declares 'func <~> (a: Int, b: Int) -> Int { a }'" '.ui_all'
select_case "a declaration the plan cannot name runs every class" \
  "declares 'extension XCUIElement: @retroactive Error {}'" '.ui_all'
sel_base="$true_base"

# UI tests follow the names a changed file declares.
select_case "a class runs with every class that uses a name its file declares" \
  'swift_change UITests/CanvasUITests.swift' '.ui == ["CanvasUITests","CommandPaletteUITests"]'
select_case "a change to appears runs every UI class" \
  'sed -i.bak "s/func appears(/func appears(_ unused: Int = 0, /" UITests/UITestWaiting.swift; rm UITests/UITestWaiting.swift.bak' \
  '.ui_all'
select_case "a name removed from a helper still selects the classes that used it" \
  'printf "import XCTest\nlet nothingUsesThis = 0\n" >UITests/CommandStripeLabels.swift' \
  '.ui == ["CommandMarksUITests","LayoutUITests","TabsUITests"]'
select_case "a deleted helper still selects the classes that used it" \
  'rm UITests/CommandStripeLabels.swift' '.ui == ["CommandMarksUITests","LayoutUITests","TabsUITests"]'
select_case "a class file whose names no other file can use runs that class alone" \
  'swift_change UITests/FormLayoutUITests.swift' '.ui == ["FormLayoutUITests"]'
select_case "InputRecordingProofTest runs its class" \
  'swift_change UITests/InputRecordingProofTest.swift' '.ui == ["InputRecordingProofTest"]'
select_case "a UITests file that cannot be read runs every class" \
  'printf "}\n" >>UITests/TabsUITests.swift' '.ui_all'
select_case "a UITests file that is not Swift runs every class" \
  'echo x >UITests/fixture.json' '.ui_all'

# Declared reads.
select_case "the exec driver runs the UI classes and the package tests that run it" \
  "other_change $tests/ExecTestSupport/Fixtures/driver.pl" \
  '.ui == ["CanvasUITests","CommandPaletteUITests","ExecPaneUITests","MapViewerUITests"]
    and (.package | index("ExecDriverTests") and index("WindowKitTests"))'
select_case "a UI test file that a package test reads runs that test" \
  'swift_change UITests/TextViewerUITests.swift' '.ui == ["TextViewerUITests"] and .package == ["WindowKitTests"]'
select_case "a declared read wins over the files known to reach no test" \
  'other_change docs/scripting.md' '.package == ["ExecDriverTests","WindowKitTests"] and .ui == []'
select_case "a folder a test declares runs it for a new file in it" \
  'echo x >examples/presenter/new.txt' '.package == ["ScriptRuntimeTests"] and .ui == []'
select_case "a generated read is declared by its inputs" \
  'other_change starter-list.pin' '.package == ["BrowserAppletTests","EasyListConversionTests"]'

select_case "a test support target the app links runs the UI suite" \
  "swift_change \$(ls $tests/AppletFixtures/*.swift | head -1)" '.ui_all and (.package_all | not)'
select_case "a path the selection does not recognize runs everything" 'echo x >mystery.txt' "$all"
select_case "a change to the selection itself runs everything" 'other_change scripts/ci-select.py' "$all"
select_case "a change to the class times runs everything" 'other_change scripts/ui-test-class-times.txt' "$all"
select_case "a script that runs the tests runs everything" 'other_change scripts/run-swift-tests.sh' "$all"
select_case "the package manifest runs everything, and the check of the target graph" \
  'swift_change Packages/UnitermKit/Package.swift' "$all and (.checks | index(\"test-ci\"))"
select_case "a Ghostty patch runs everything" \
  'other_change $(ls ThirdParty/ghostty-patches/*.patch | head -1)' "$all"
expect_plan "a changed proof input starts the offline Ghostty job" '$plan.ghostty_offline'
select_case "the files known to reach no test run none" \
  'other_change tart.pin; other_change .gitignore; other_change .rumdl.toml; other_change .cg.yaml; mkdir -p .claude/skills; echo x >.claude/skills/new.swift; other_change docs/glossary.md; echo x >Support/Branding/new.txt' \
  "$nothing"

# The Makefile and the workflows are compared by what each kind of job runs.
edit() {
  local file="$1" from="$2" to="$3"
  python3 - "$file" "$from" "$to" <<'PY'
import sys
path, old, new = sys.argv[1:4]
text = open(path).read()
assert old in text, (path, old)
open(path, "w").write(text.replace(old, new, 1))
PY
}

select_case "a Makefile edit that changes neither test job adds no tests" \
  'edit Makefile "## Show this help" "## Show the help"' "$nothing"
select_case "a Makefile edit of the UI job adds only UI tests" \
  'edit Makefile "-collect-test-diagnostics never" "-collect-test-diagnostics on-failure"' \
  '.ui_all and .package == [] and (.package_all | not)'
select_case "a Makefile edit of the package job adds only package tests" \
  'edit Makefile "TEST_TIME_LIMIT ?= 120" "TEST_TIME_LIMIT ?= 121"' '.package_all and .ui == [] and (.ui_all | not)'
select_case "a change to SHELL counts as a difference" \
  'edit Makefile "SHELL := bash -o pipefail" "SHELL := bash -eo pipefail"' "$all"
select_case "a new export counts as a difference" \
  'printf "export UNITERM_FIXTURE := 1\n" >>Makefile' "$all"
select_case "a change to a macOS check's recipe runs that check" \
  'edit Makefile "swift format lint --strict" "swift format lint"' "$nothing and .checks == [\"fmt-check\",\"test-ci\"]"
select_case "a change to the top-level env of ci.yml counts as a difference" \
  'edit .github/workflows/ci.yml "permissions:" "env:
  UNITERM_FIXTURE: 1

permissions:"' "$all"
select_case "a comment in ci.yml adds no tests" 'other_change .github/workflows/ci.yml' "$nothing"
expect_plan "a ci.yml change starts the offline job, and the macOS checks have a job" \
  '$plan.ghostty_offline and ($plan.package | not) and ($ghostty_before | contains("test-ci"))'
select_case "a change to the app job's steps runs only the UI suite" \
  'edit .github/workflows/ci.yml "- name: Mark the shard start for crash reports" "- name: Mark the start"' \
  '.ui_all and .package == [] and (.package_all | not)'
select_case "a change to a setup action runs both kinds of test" \
  'edit .github/actions/macos-setup/action.yml "xcodebuild -downloadComponent MetalToolchain" "xcodebuild -downloadComponent Metal"' \
  "$all"
select_case "the rerun and nightly workflows run no test" \
  'other_change .github/workflows/nightly.yml; other_change .github/workflows/rerun-unstarted.yml' "$nothing"

# A dry run of make strips what says whether a failed line fails.
select_case "a recipe line that starts ignoring its failure counts as a difference" \
  'edit Makefile "@shard_classes=" "-@shard_classes="' '.ui_all and (.package_all | not)'
select_case "a package recipe line that starts ignoring its failure counts too" \
  'edit Makefile "	if [[ -n \"\$(log_store_targets)\" ]]" "	-if [[ -n \"\$(log_store_targets)\" ]]"' \
  '.package_all and (.ui_all | not)'
select_case "a change to how the recipe finds the log store classes counts as a package difference" \
  'edit Makefile "LogStoreTests.swift'\'' 2>/dev/null" "LogTests.swift'\'' 2>/dev/null"' '.package_all and (.ui_all | not)'
for special in .IGNORE: .SILENT: .POSIX: .ONESHELL:; do
  select_case "$special counts as a difference" "printf '$special\n' >>Makefile" "$all"
done

# The macOS checks run when their inputs change.
select_case "a Swift change runs the format check" 'swift_change UITests/TabsUITests.swift' '.checks == ["fmt-check"]'
select_case "a scan that must run under macOS's bash runs when it changes" \
  'other_change scripts/check-private-webkit.sh' '.checks == ["check-private-webkit","test-ci"]'
select_case "what the scans' self-tests share runs those scans, and no test" \
  'other_change scripts/self-test-lib.sh' \
  '.checks == ["check-path-names","check-private-webkit","test-ci"] and (.package_all | not) and (.ui_all | not)'
select_case "a project edit that drops a helper's entitlement runs the helper sandbox check" \
  'other_change Helpers/ImageDecoder/ImageDecoder.entitlements' '.checks | index("test-helper-sandbox")'
select_case "a project edit runs the helper sandbox check" \
  'swift_change uniterm.xcodeproj/project.pbxproj' '.checks | index("test-helper-sandbox")'
select_case "an edit to a helper sandbox test runs the helper sandbox check" \
  "swift_change $tests/TextViewerAppletTests/HelperSandboxTests.swift" '.checks | index("test-helper-sandbox")'

# A due check joins a macOS job that already starts, the SwiftPM preparation among them, and gets a
# job of its own only when none does.
sel_reset
other_change "$sel/scripts/ci-result.sh"
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Change"
ci_plan SWIFTPM_HIT=false || select_fail "a SwiftPM miss with only checks: the plan failed"
expect_plan "a due check runs in the SwiftPM job when no other job starts" \
  '$plan.swiftpm and ($plan.package | not) and ($plan.app | not)'
if ! grep -q '^swiftpm_checks_before=test-ci$' "$sel.output"; then
  select_fail "a due check runs in the SwiftPM job: the plan gives it no checks"
fi
echo "PASS: the SwiftPM job is given the due checks"
sel_reset
swift_change "$sel/UITests/TabsUITests.swift"
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Change"
ci_plan SWIFTPM_HIT=false || select_fail "a SwiftPM miss with a UI job: the plan failed"
if ! grep -q '^swiftpm_checks_before=$' "$sel.output"; then
  select_fail "a due check joins the UI job over the SwiftPM job: $(cat "$sel.output")"
fi
echo "PASS: a due check joins a test job before the SwiftPM job"
if ! sed -n '/^  swiftpm:$/,/^  package:$/p' "$root/.github/workflows/ci.yml" |
  grep -qF 'make ci-package-job CHECKS_BEFORE="$CHECKS_BEFORE" CHECKS_AFTER="$CHECKS_AFTER"'; then
  echo "FAIL: the SwiftPM job does not run the checks the plan gives it" >&2
  exit 1
fi
echo "PASS: the SwiftPM job runs the checks the plan gives it"

# A pull request cannot save the Ghostty cache that others read, so a lost one alone starts no job there.
sel_reset
other_change "$sel/README.md"
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Change"
ci_plan GHOSTTY_HIT=false || select_fail "a pull request with no Ghostty cache: the plan failed"
expect_plan "a lost Ghostty cache alone starts no offline job on a pull request" \
  '($plan.ghostty_offline | not) and ($plan.package | not) and ($plan.app | not)'

# Whatever the selection, a label asks for everything.
sel_reset
other_change "$sel/README.md"
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Change"
ci_plan PR_LABELS="bug ci/full" || select_fail "the ci/full label: the plan failed"
expect_plan "the ci/full label runs everything" '$plan.full and $plan.app and $plan.package'
ci_plan PR_LABELS="ci/full-ish" || select_fail "a label that only contains ci/full: the plan failed"
expect_plan "a label that only contains ci/full does nothing" '$plan.app == false and $plan.package == false'

# The labels are read from GitHub, so a rerun sees the current ones, and a failed read runs everything.
cat >"$scratch/label-gh" <<'FAKE'
#!/usr/bin/env bash
[[ "$*" == "api repos/o/r/issues/9/labels?per_page=100 --jq .[].name" ]] || exit 2
[[ "$FAKE_LABELS" != fail ]] || exit 1
printf '%s\n' "$FAKE_LABELS"
FAKE
chmod +x "$scratch/label-gh"
ci_plan PR_NUMBER=9 GITHUB_REPOSITORY=o/r CI_SELECT_GH="$scratch/label-gh" FAKE_LABELS=ci/full ||
  select_fail "current labels: the plan failed"
expect_plan "the current labels are read from GitHub, not the event" '$plan.full'

# A later push's event may name no label, so the label holds because GitHub is asked again.
other_change "$sel/README.md"
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "A later push"
ci_plan PR_NUMBER=9 GITHUB_REPOSITORY=o/r CI_SELECT_GH="$scratch/label-gh" FAKE_LABELS=ci/full ||
  select_fail "a later push: the plan failed"
expect_plan "the ci/full label holds across a later push" '$plan.full'
ci_plan PR_NUMBER=9 GITHUB_REPOSITORY=o/r CI_SELECT_GH="$scratch/label-gh" FAKE_LABELS=bug ||
  select_fail "a removed label: the plan failed"
expect_plan "a removed ci/full label stops applying" '$plan.full | not'
ci_plan PR_NUMBER=9 GITHUB_REPOSITORY=o/r CI_SELECT_GH="$scratch/label-gh" FAKE_LABELS=fail ||
  select_fail "unreadable labels: the plan failed"
expect_plan "labels that cannot be read run everything" '$plan.full'

# Events other than a pull request. A push to main runs no tests, and seeds what pull requests read.
ci_plan GITHUB_EVENT_NAME=push || select_fail "a push: the plan failed"
expect_plan "a push to main starts no test job" '$plan.package == false and $plan.app == false'
expect_plan "a push with both caches present starts no macOS job" \
  '$plan.swiftpm == false and $plan.ghostty_offline == false'
ci_plan GITHUB_EVENT_NAME=push GHOSTTY_HIT=false || select_fail "a push with no Ghostty cache: the plan failed"
expect_plan "a push rebuilds main's Ghostty cache when GitHub evicted it, and runs no tests" \
  '$plan.ghostty_offline and $plan.package == false and $plan.app == false'
ci_plan GITHUB_EVENT_NAME=push SWIFTPM_HIT=false || select_fail "a push with no SwiftPM cache: the plan failed"
expect_plan "a SwiftPM miss on a push starts the macOS job that saves the cache" '$plan.swiftpm'
for event in workflow_dispatch schedule merge_group; do
  ci_plan GITHUB_EVENT_NAME="$event" BASE_SHA= HEAD_SHA= || select_fail "a $event run: the plan failed"
  expect_plan "a $event run runs everything" '$plan.full and $plan.ghostty_offline'
done
ci_plan BASE_SHA=0000000000000000000000000000000000000000 || select_fail "no base: the plan failed"
expect_plan "a pull request with no readable base runs everything" '$plan.full'
ci_plan BASE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa || select_fail "unavailable history: the plan failed"
expect_plan "unavailable history runs everything" '$plan.full'
ci_plan BASE_SHA="$(git -C "$sel" rev-parse HEAD)" || select_fail "an empty diff: the plan failed"
expect_plan "an empty diff runs everything" '$plan.full'

# A rename is a deletion and an addition, and a pull request is compared from its merge base.
sel_reset
git -C "$sel" mv App/AppDelegate.swift Notes.md
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Rename"
ci_plan || select_fail "a rename: the plan failed"
expect_plan "code renamed to Markdown still runs the tests of the code" '$plan.package and $plan.app'
sel_reset
other_change "$sel/README.md"
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Docs"
docs_head="$(git -C "$sel" rev-parse HEAD)"
git -C "$sel" checkout --quiet --detach "$sel_base"
swift_change "$sel/App/AppDelegate.swift"
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Base moved"
moved_base="$(git -C "$sel" rev-parse HEAD)"
git -C "$sel" checkout --quiet --detach "$docs_head"
ci_plan BASE_SHA="$moved_base" || select_fail "a moved base: the plan failed"
expect_plan "a pull request is compared from its merge base" '$plan.app == false and $plan.package == false'

# The changes job checks out the merge of the pull request into main, and the selection reads that tree.
# Arguments: a name, the pull request's change, main's change since the branch point, and a jq filter on
# the CI plan's {package, ui}.
merged_case() {
  local name="$1" pull="$2" landed="$3" filter="$4" head landed_head
  sel_reset
  (cd "$sel" && eval "$pull")
  git -C "$sel" add -A
  git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Pull request"
  head="$(git -C "$sel" rev-parse HEAD)"

  git -C "$sel" checkout --quiet --detach "$sel_base"
  (cd "$sel" && eval "$landed")
  git -C "$sel" add -A
  git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Landed on main"
  landed_head="$(git -C "$sel" rev-parse HEAD)"
  git -C "$sel" -c core.hooksPath=/dev/null merge --quiet --no-ff -m "Merge" "$head"

  ci_plan BASE_SHA="$landed_head" HEAD_SHA="$head" || select_fail "$name: the CI plan failed"
  jq -ne --argjson plan "$(output_of plan)" --argjson package "$(output_of package_matrix)" \
    --argjson app "$(output_of app_matrix)" --argjson elsewhere '[]' "$ci_selected | $filter" >/dev/null ||
    select_fail "$name: the plan does not satisfy $filter: $(cat "$sel.output")"
  echo "PASS: $name"
}

moved_test="$tests/ThemeTests/ThemePaletteTests.swift"
merged_case "a test that main moved runs where the merge holds it" "swift_change $moved_test" \
  "git mv $moved_test $tests/AtomicFileTests/" '.package == ["AtomicFileTests"] and .ui == []'
moved_source="$(cd "$sel" && ls Packages/UnitermKit/Sources/TableData/*.swift | head -1)"
merged_case "a source file that main moved between modules runs its new module's tests" \
  "swift_change $moved_source" "git mv $moved_source Packages/UnitermKit/Sources/AtomicFile/" \
  '.package == "all" or (.package | index("AtomicFileTests"))'
merged_case "main's own Makefile edit is not the pull request's" \
  'edit Makefile "## Show this help" "## Show the help"' \
  'edit Makefile "-collect-test-diagnostics never" "-collect-test-diagnostics on-failure"' \
  '.package == [] and .ui == []'
merged_case "main's own workflow edit is not the pull request's" 'other_change .github/workflows/ci.yml' \
  'edit .github/workflows/ci.yml "- name: Mark the shard start for crash reports" "- name: Mark the start"' \
  '.package == [] and .ui == []'

# A checkout that is neither that merge nor the branch holds a tree that no range describes.
sel_reset
other_change "$sel/README.md"
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Docs"
described="$(git -C "$sel" rev-parse HEAD)"
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet --allow-empty -m "Something else"
ci_plan HEAD_SHA="$described" || select_fail "another checkout: the plan failed"
expect_plan "a checkout of neither the merge nor the branch runs everything" '$plan.full'

# The plan names each job by what it runs, and the reports that read CI's runs match on the names.
if ! grep -qF 'name: package (${{ matrix.label }})' "$root/.github/workflows/ci.yml" ||
  ! grep -qF 'name: app (${{ matrix.label }})' "$root/.github/workflows/ci.yml"; then
  echo "FAIL: ci.yml's test jobs are not named by their matrix label" >&2
  exit 1
fi
echo "PASS: ci.yml names each test job by its plan's label"

# Package test times come from the logs of one full CI run. A run that skipped targets, or a half that
# failed, would rewrite the file with only part of them.
package_times_bin="$scratch/package-times-bin"
mkdir -p "$package_times_bin"
cat >"$package_times_bin/gh" <<'FAKE'
#!/usr/bin/env bash
if [[ "$1" == api ]]; then
  printf '{"jobs":[{"id":1,"name":"%s","conclusion":"success"},{"id":2,"name":"%s","conclusion":"%s"}]}' \
    "${FAKE_JOB0:-package (0)}" "${FAKE_JOB1:-package (1)}" "${FAKE_RESULT1:-success}"
  exit
fi
prefix="package (${8})	Run the job	2026-12-01T00:00:00Z "
if [[ "$8" == 1 ]]; then
  printf "%sTest Case '-[ThemeTests.ThemeTests testA]' passed (1.250 seconds).\n" "$prefix"
  printf "%sTest Case '-[ThemeTests.MoreTests testB]' skipped (0.250 seconds).\n" "$prefix"
else
  printf "%sTest Case '-[AtomicFileTests.AtomicFileTests testC]' passed (2.000 seconds).\n" "$prefix"
fi
FAKE
chmod +x "$package_times_bin/gh"

package_times() {
  PATH="$package_times_bin:$PATH" env "$@" python3 "$root/scripts/package-test-times.py" 1 \
    >"$scratch/package-times" 2>"$scratch/log"
}

if ! package_times || [[ "$(grep -v '^#' "$scratch/package-times")" != $'AtomicFileTests 2.0\nThemeTests 1.5' ]] ||
  ! grep -qF "no time for WindowKitTests" "$scratch/log"; then
  echo "FAIL: the package times do not sum a full run by target, or do not name a target without one" >&2
  cat "$scratch/package-times" "$scratch/log" >&2
  exit 1
fi
echo "PASS: the package times sum a full run by target, and name each target without one"
if ! package_times FAKE_JOB0="full / package (0)" FAKE_JOB1="full / package (1)"; then
  echo "FAIL: the package times do not read a nightly run" >&2
  cat "$scratch/log" >&2
  exit 1
fi
echo "PASS: the package times read a nightly run"
for refusal in 'FAKE_JOB0=package (0, subset)|ran a subset' 'FAKE_RESULT1=failure|did not pass' \
  'FAKE_JOB1=app (0)|lacks the job'; do
  if package_times "${refusal%|*}" || ! grep -qF "${refusal#*|}" "$scratch/log"; then
    echo "FAIL: the package times read a run they should refuse: $refusal" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
done
echo "PASS: the package times refuse a subset, a failed job, and a missing half"

# The replay says what selection would skip over merged pull requests, by the selection's own rule. It
# reads a manifest of its own, so the shares follow from these four test targets alone. The one without
# a recorded time counts as the mean of the other three, 30. So the two that reach TableData are 60 of
# 120 seconds. Its two UI classes take 1 and 3 minutes, and its map gives TableData the first.
replay_root="$scratch/replay-root"
mkdir -p "$replay_root/Packages/UnitermKit" "$replay_root/UITests" "$replay_root/scripts" \
  "$replay_root/uniterm.xcodeproj"
echo 'productName = TableData;' >"$replay_root/uniterm.xcodeproj/project.pbxproj"
for class in AUITests BUITests; do
  printf 'import XCTest\n\nfinal class %s: XCTestCase {\n  func testA() {}\n}\n' "$class" \
    >"$replay_root/UITests/$class.swift"
done
printf '@smoke: BUITests\nTableData: AUITests\n' >"$replay_root/scripts/ui-test-map.txt"
printf 'AUITests 60\nBUITests 180\n' >"$scratch/replay-ui-times"
cat >"$replay_root/Packages/UnitermKit/Package.swift" <<'MANIFEST'
let package = Package(
  products: [.library(name: "TableData", targets: ["TableData"])],
  targets: [
    .target(name: "TableData"),
    .testTarget(name: "TableDataTests", dependencies: ["TableData"]),
    .testTarget(name: "FirstTests"),
    .testTarget(name: "SecondTests"),
    .testTarget(name: "UntimedTests", dependencies: ["TableData"]),
  ])
MANIFEST
cat >"$scratch/replay-gh" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
"api repos/o/r/pulls?"*"&page=1 --jq "*)
  printf '2026-12-02T00:00:00Z 11\n2026-12-03T00:00:00Z 12\n2026-12-01T00:00:00Z 10\n' ;;
"api repos/o/r/pulls?"*) ;;
"api --paginate repos/o/r/pulls/10/files?"*) echo README.md ;;
"api --paginate repos/o/r/pulls/11/files?"*) echo Packages/UnitermKit/Sources/TableData/Anything.swift ;;
"api --paginate repos/o/r/pulls/12/files?"*) printf 'Packages/UnitermKit/Package.swift\nApp/AppDelegate.swift\n' ;;
*) exit 2 ;;
esac
FAKE
chmod +x "$scratch/replay-gh"
printf 'TableDataTests 30\nFirstTests 10\nSecondTests 50\n' >"$scratch/replay-times"
if ! CI_SELECT_ROOT="$replay_root" CI_SELECT_GH="$scratch/replay-gh" python3 "$root/scripts/ci-select.py" replay \
  --count 70 --repo o/r --times "$scratch/replay-times" --ui-times "$scratch/replay-ui-times" >"$scratch/log" 2>&1; then
  echo "FAIL: the replay failed" >&2
  cat "$scratch/log" >&2
  exit 1
fi
for line in 'Pull requests: 3, #10 to #12, merged 2026-12-01 to 2026-12-03' \
  '2 need a build. Median share of package test seconds skipped: 25.0% of those, 50.0% of all 3.' \
  'Of those that need a build, 1 run every package test and 0 run none.' \
  'Source outside the package forces every package test in 1, and alone in 0.' \
  'Median UI minutes of 4.0: 4.0 without the map and 2.5 with it. Mean: 4.0 and 2.5.' \
  'Full UI suite: 2 without the map and 1 with it. No UI test: 0 and 0.' \
  'Of the 2 that change app source, 1 still run the full UI suite. Their median is 2.5 UI minutes.' \
  'The other 1 run a median of 1.0 UI minutes, from 1.0 to 1.0.'; do
  if ! grep -qF -- "$line" "$scratch/log"; then
    echo "FAIL: the replay does not say: $line" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
done
echo "PASS: the replay gives the share of package test seconds skipped over merged pull requests"

# The package jobs split by recorded time. A target with no time counts as the mean of the others, so
# it is planned for like any other.
if ! python3 -B - "$root/scripts/ci-select.py" >"$scratch/log" 2>&1 <<'PY'; then
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ci_select", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
times = {"A": 900.0, "B": 500.0, "C": 400.0, "D": 100.0}
groups = module.package_groups
# Short in time however many targets, and long in time however few.
assert groups(["B", "C", "D"], times, 1200) == [["B", "C", "D"]], groups(["B", "C", "D"], times, 1200)
assert groups(["A", "B"], times, 1200) == [["A"], ["B"]], groups(["A", "B"], times, 1200)
# Largest first into the lighter job.
assert groups(list(times), times, 1200) == [["A", "D"], ["B", "C"]], groups(list(times), times, 1200)
# The mean of the recorded times is 475 seconds, so three new targets outgrow one job.
split = groups(["New1", "New2", "New3"], times, 1200)
assert sorted(sum(split, [])) == ["New1", "New2", "New3"] and len(split) == 2, split
# With no time recorded at all, every target is still in a job.
split = groups(["X", "Y"], {}, 1200)
assert sorted(sum(split, [])) == ["X", "Y"], split
# One target is never split.
assert groups(["A"], times, 10) == [["A"]]
PY
  echo "FAIL: the package jobs do not split by recorded time" >&2
  cat "$scratch/log" >&2
  exit 1
fi
echo "PASS: the package jobs split by recorded time, and a target with no time is planned for"

# A shared job's step holds the package tests too, so their recorded seconds count against its limit.
rebase_sel 'edit scripts/ci-job-times.txt "ui_test_step_seconds 3000" "ui_test_step_seconds 700"'
select_case "a long package test target and a UI class" \
  "swift_change \$(ls $tests/WindowKitTests/*.swift | head -1); swift_change UITests/TabsUITests.swift" \
  '.package == ["WindowKitTests"] and .ui == ["TabsUITests"]'
expect_plan "a selection whose package tests outgrow the step takes a job of each kind" \
  '$plan.package and ($package.include | length) == 1 and ($app.include | length) == 1 and $app.include[0].targets == ""'
select_case "a short package test target and a UI class" \
  "swift_change \$(ls $tests/ThemeTests/*.swift | head -1); swift_change UITests/TabsUITests.swift" \
  '.package == ["ThemeTests"]'
expect_plan "a short selection still shares one job under the same limit" \
  '($plan.package | not) and $app.include[0].targets == "ThemeTests"'
sel_base="$true_base"

# The selection reads the target graph from the manifest's text. SwiftPM's own view must be the same.
python3 -B - "$root" "$scratch/graph.json" "$scratch/graph-doctored.json" <<'PY'
import importlib.util, json, os, sys
root = sys.argv[1]
sys.path.insert(0, os.path.join(root, "scripts"))
spec = importlib.util.spec_from_file_location("ci_select", os.path.join(root, "scripts/ci-select.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
layout = module.Layout(root)
kinds = {"target": "regular", "testTarget": "test", "executableTarget": "executable", "binaryTarget": "binary"}
targets = [
    {"name": name, "type": kinds[kind], "path": folder,
     "dependencies": [{"byName": [other, None]} for other in names]}
    for name, (kind, names, folder) in layout.targets.items()
]
products = [
    {"name": name, "type": {"library": ["automatic"]}, "targets": names} for name, names in layout.products.items()
]
json.dump({"targets": targets, "products": products}, open(sys.argv[2], "w"))

# A selected run looks for a target's log store classes under Tests/ by the target's name.
for path in module.files_under(root, f"{module.PACKAGE}/Tests", "LogStoreTests.swift"):
    assert layout.owner(path) == path.split("/")[3], f"{path} is not under Tests/{layout.owner(path)}"

for target in targets:
    if target["name"] == "TableDataTests":
        target["dependencies"] = []
    if target["name"] == "ThemeTests":
        target["name"] = "ThemeTestsRenamed"
json.dump({"targets": targets, "products": products}, open(sys.argv[3], "w"))
PY
if ! python3 "$root/scripts/ci-select.py" graph --check "$scratch/graph.json" >"$scratch/log" 2>&1; then
  echo "FAIL: the graph check refuses a dump of the selection's own view" >&2
  cat "$scratch/log" >&2
  exit 1
fi
if python3 "$root/scripts/ci-select.py" graph --check "$scratch/graph-doctored.json" >"$scratch/log" 2>&1 ||
  ! grep -qF "TableDataTests" "$scratch/log" || ! grep -qF "ThemeTestsRenamed" "$scratch/log"; then
  echo "FAIL: the graph check does not name the targets that differ" >&2
  cat "$scratch/log" >&2
  exit 1
fi
echo "PASS: the graph check names each target that differs from the manifest's own view"

# A local run prints its range, what it leaves out, and the rule behind each test, then runs them. The
# runners are stand-ins committed to the copy, so their calls are all a run leaves.
sel_reset
cat >"$sel/scripts/ui-test-runner.sh" <<'FAKE'
#!/usr/bin/env bash
echo "ui-test-runner $*" >>"$FAKE_CALLS"
FAKE
cat >"$sel/scripts/run-ui-tests-in-vm.sh" <<'FAKE'
#!/usr/bin/env bash
echo "vm $*" >>"$FAKE_CALLS"
FAKE
git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Stand-in runners"
sel_base="$(git -C "$sel" rev-parse HEAD)"
xcode_bin="$scratch/no-xcode-bin"
mkdir -p "$xcode_bin"
printf '#!/bin/sh\nexit 1\n' >"$xcode_bin/xcodebuild"
printf '#!/bin/sh\necho "make $*" >>"$FAKE_CALLS"\n' >"$xcode_bin/fake-make"
chmod +x "$xcode_bin/xcodebuild" "$xcode_bin/fake-make"

# Arguments: a name, the expected exit status, the expected calls, then the command's arguments.
local_run() {
  local name="$1" want="$2" calls="$3" status=0
  shift 3
  : >"$scratch/calls"
  PATH="$xcode_bin:$PATH" FAKE_CALLS="$scratch/calls" UI_TEST_RUNNER=vm CI_SELECT_ROOT="$sel" \
    python3 "$root/scripts/ci-select.py" local "$@" >"$sel.local" 2>&1 || status=$?
  if [[ "$status" != "$want" || "$(cat "$scratch/calls")" != "$calls" ]]; then
    select_fail "$name: expected exit $want and calls \"$calls\", got exit $status and \"$(cat "$scratch/calls")\""
  fi
  echo "PASS: $name"
}

expect_local_text() {
  local name="$1" text="$2"
  grep -qF -- "$text" "$sel.local" || select_fail "$name: the output lacks: $text"
  echo "PASS: $name"
}

swift_change "$sel/UITests/TabsUITests.swift"
local_run "a UI selection runs through the saved runner" 0 \
  "ui-test-runner test-app-shard SHARD=0 SHARDS=1 UI_CLASSES=TabsUITests"
expect_local_text "a local run prints its range" "Range: uncommitted changes against HEAD"
expect_local_text "a local run says what it leaves out" "Left out: every commit"
expect_local_text "a local run names the rule behind each test" "TabsUITests: UITests/TabsUITests.swift changed"
local_run "a dry run runs nothing" 0 "" --dry-run

# A range that cannot be read must not read as no change.
broken_git_bin="$scratch/broken-git-bin"
mkdir -p "$broken_git_bin"
cat >"$broken_git_bin/git" <<FAKE
#!/usr/bin/env bash
[[ " \$* " != *" diff "* ]] || exit 128
exec "$(command -v git)" "\$@"
FAKE
chmod +x "$broken_git_bin/git"
real_xcode_bin="$xcode_bin"
xcode_bin="$broken_git_bin:$real_xcode_bin"
local_run "a range git cannot list fails the run" 1 ""
expect_local_text "the failure says the range could not be read" "could not list the changes"
xcode_bin="$real_xcode_bin"

swift_change "$sel/$(cd "$sel" && ls $tests/ThemeTests/*.swift | head -1)"
local_run "without Xcode, package and UI tests share one VM run" 0 \
  "vm test-planned-here PACKAGE_STEP=test-package-planned UI_STEP=test-app-shard-here PACKAGE_TARGETS=ThemeTests SHARD=0 SHARDS=1 UI_CLASSES=TabsUITests"
local_run "the package kind alone runs no UI test" 0 \
  "vm test-package-planned PACKAGE_TARGETS=ThemeTests" --kind package

git -C "$sel" add -A
git -C "$sel" -c core.hooksPath=/dev/null commit --quiet -m "Change"
local_run "uncommitted files alone leave commits out" 0 ""
local_run "a named base widens the range to its merge base" 0 \
  "vm test-package-planned PACKAGE_TARGETS=ThemeTests" --kind package --base "$sel_base"
expect_local_text "a widened range names its merge base" "the merge base of $sel_base and HEAD"

swift_change "$sel/Packages/UnitermKit/Package.swift"
local_run "the full UI suite stops the run until it is asked for by name" 1 ""
expect_local_text "the stop says how to ask" "FULL_UI=1"
local_run "FULL_UI runs the full suite" 0 "ui-test-runner test-app" --kind app --full-ui
local_run "the package kind never stops for the UI suite" 0 "vm test-package" --kind package

flags="$(make -C "$root" -n test-changed BASE=main DRY_RUN=1 FULL_UI=1 2>/dev/null)"
if [[ "$flags" != *'ci-select.py local --base "main" --dry-run --full-ui'* ]]; then
  echo "FAIL: make test-changed does not pass its variables: $flags" >&2
  exit 1
fi
echo "PASS: make test-changed passes BASE, DRY_RUN, and FULL_UI"

# The plan's names are held to the built bundle's list before a shard is split.
printf 'ATests 2\nBTests 3\nCTests 1\n' >"$scratch/bundle.txt"
printf 'ATests 10\nBTests 10\nCTests 1000\n' >"$scratch/bundle-times.txt"
split_shards() {
  "$root/scripts/shard-ui-tests.sh" "$1" "$2" "$scratch/bundle.txt" "$scratch/split-count" \
    "$scratch/bundle-times.txt" "$3" 2>&1 | tr '\n' ' '
}
if "$root/scripts/shard-ui-tests.sh" 0 1 "$scratch/bundle.txt" "$scratch/split-count" "" "ATests DTests" \
  >"$scratch/split-out" 2>&1 || ! grep -qF "the bundle lacks: DTests" "$scratch/split-out"; then
  echo "FAIL: a selection that names a test the bundle lacks did not fail" >&2
  exit 1
fi
echo "PASS: a selection that names a test the bundle lacks fails"
if [[ "$(split_shards 0 1 "ATests CTests")" != "ATests CTests " || "$(cat "$scratch/split-count")" != 3 ]]; then
  echo "FAIL: a shard does not split the selected classes alone" >&2
  exit 1
fi
echo "PASS: a shard splits only the selected classes"
if [[ "$(split_shards 0 3 "ATests BTests CTests")$(split_shards 1 3 "ATests BTests CTests")$(split_shards 2 3 "ATests BTests CTests")" != "ATests BTests CTests " ]]; then
  echo "FAIL: one slow class leaves a shard of a small selection empty" >&2
  exit 1
fi
echo "PASS: no shard of a small selection is left empty"

# The plan's lists that another file owns.
proof_listed="$(python3 -c 'import importlib.util, sys
sys.path.insert(0, sys.argv[1])
spec = importlib.util.spec_from_file_location("s", sys.argv[1] + "/ci-select.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
print("\n".join(sorted(module.PROOF_INPUTS)))' "$root/scripts")"
proof_owned="$(sed -n '/^inputs=(/,/^)/p' "$root/scripts/ghostty-proof-key.sh" | sed '1d;$d' | tr -d ' ' | LC_ALL=C sort)"
if [[ "$(LC_ALL=C sort <<<"$proof_listed")" != "$proof_owned" ]]; then
  echo "FAIL: the plan's proof inputs differ from the proof key's: $proof_listed" >&2
  exit 1
fi
echo "PASS: the plan starts the offline job for the proof key's own inputs"

# The check that holds every repo read to the helper is part of make check.
check_recipes="$(make -C "$root" -n check 2>/dev/null)"
if ! grep -qx 'scripts/check-repo-reads.py' <<<"$check_recipes"; then
  echo "FAIL: make check does not run the repo read check" >&2
  exit 1
fi
echo "PASS: make check runs the repo read check"
"$root/scripts/check-repo-reads.py" --self-test
echo "PASS: the repo read check refuses every other way to a repo path"

# The selection sees a program a test launches only through the test target's dependencies.
if ! grep -qx 'scripts/check-helper-launches.py' <<<"$check_recipes"; then
  echo "FAIL: make check does not run the launched program check" >&2
  exit 1
fi
echo "PASS: make check runs the launched program check"
"$root/scripts/check-helper-launches.py" --self-test
echo "PASS: the launched program check refuses a launch without its dependency"

# Every app source target, file of App/, helper, and UI class has an entry in the map.
if ! grep -qx 'scripts/check-ui-test-map.py' <<<"$check_recipes"; then
  echo "FAIL: make check does not run the UI test map check" >&2
  exit 1
fi
echo "PASS: make check runs the UI test map check"
"$root/scripts/check-ui-test-map.py" --self-test
echo "PASS: the UI test map check passes its own cases"

# The Janet and GhosttyKit boundary checks fail when a scan of theirs did not run, which their own
# cases plant.
for boundary in check-janet-isolation check-ghosttykit-imports; do
  if ! grep -qx "scripts/$boundary.sh --self-test" <<<"$check_recipes"; then
    echo "FAIL: make check does not run the cases of $boundary" >&2
    exit 1
  fi
  "$root/scripts/$boundary.sh" --self-test
  echo "PASS: $boundary refuses each violation, and each scan that could not run"
done

# Arguments: a name, the text the check must report, and a command that breaks the copy of the tree.
map_check_refuses() {
  local name="$1" text="$2" change="$3"
  sel_reset
  (cd "$sel" && eval "$change")
  if "$root/scripts/check-ui-test-map.py" "$sel" >"$scratch/log" 2>&1 || ! grep -qF -- "$text" "$scratch/log"; then
    echo "FAIL: $name: the map check does not report: $text" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

sel_reset
if ! "$root/scripts/check-ui-test-map.py" "$sel" >"$scratch/log" 2>&1; then
  echo "FAIL: the map check refuses this tree" >&2
  cat "$scratch/log" >&2
  exit 1
fi
echo "PASS: the map covers this tree"
map_check_refuses "a source target with no entry fails make check" "TableData has no entry" \
  'edit scripts/ui-test-map.txt "TableData: -" ""'
map_check_refuses "a helper with no entry fails make check" "Helpers/Zz has no entry" \
  'mkdir Helpers/Zz; echo "import Foundation" >Helpers/Zz/main.swift'
map_check_refuses "a UI class with no entry fails make check" "ZzUITests has no entry" \
  'printf "import XCTest\n\nfinal class ZzUITests: UnitermUITestCase {\n  func testA() {}\n}\n" >UITests/ZzUITests.swift'
map_check_refuses "a file of App/ with no entry fails make check" "App/Zz.swift has no entry" 'echo x >App/Zz.swift'
map_check_refuses "an entry for a class the sources lack fails make check" "DataViewerZzUITests" \
  'edit scripts/ui-test-map.txt "DataViewerUITests" "DataViewerZzUITests"'
sel_reset

# The Linux job looks up the macOS runners' caches, so its keys name their architecture.
if ! grep -qF 'echo "key=swiftpm-v1-ARM64-${xcode_build}-${PINS_HASH}" >>"$GITHUB_OUTPUT"' "$root/.github/workflows/ci.yml" ||
  ! grep -qF 'echo "key=swiftpm-v1-${RUNNER_ARCH}-${xcode_build}-${PINS_HASH}" >>"$GITHUB_OUTPUT"' "$root/.github/workflows/ci.yml" ||
  [[ "$(grep -c "key: ghostty-ARM64-\${{ hashFiles('ghostty.pin', 'scripts/build-ghostty.sh', 'ThirdParty/ghostty-patches/\*.patch') }}" "$root/.github/workflows/ci.yml")" != 2 ]]; then
  echo "FAIL: the Linux cache lookups do not name the macOS runners' keys" >&2
  exit 1
fi
echo "PASS: the Linux cache lookups name the ARM64 keys the macOS jobs save"

# make check holds the ADR's static boundaries, and the Linux checks job is where CI runs it. The
# required check needs that job.
checks_job="$(sed -n '/^  checks:$/,/^  [a-z-]*:$/p' "$root/.github/workflows/ci.yml")"
ci_job_block="$(sed -n '/^  ci:$/,$p' "$root/.github/workflows/ci.yml")"
if ! grep -qx '        run: make lint check test-ci' <<<"$checks_job" || ! grep -qF 'needs: [changes, checks,' <<<"$ci_job_block" ||
  ! grep -qF 'CHECKS_RESULT: ${{ needs.checks.result }}' <<<"$ci_job_block"; then
  echo "FAIL: the required check does not wait for a job that runs make check" >&2
  exit 1
fi
echo "PASS: CI runs make check, and the required check waits for it"

# The one required check holds each job to the plan.
plan_json() {
  printf '{"package":%s,"app":%s,"swiftpm":%s,"ghostty_offline":%s,"full":%s}' "$@"
}

expect_result() {
  local name="$1" expected="$2" plan="$3" swiftpm="$4" package="$5" app="$6" ghostty="$7" actual=0
  local changes="${8:-success}" checks="${9-success}"
  env -u GITHUB_STEP_SUMMARY CHANGES_RESULT="$changes" CHECKS_RESULT="$checks" PLAN="$plan" \
    SWIFTPM_RESULT="$swiftpm" PACKAGE_RESULT="$package" APP_RESULT="$app" GHOSTTY_OFFLINE_RESULT="$ghostty" \
    bash "$root/scripts/ci-result.sh" >"$scratch/log" 2>&1 || actual=$?
  if [[ "$actual" != "$expected" ]]; then
    echo "FAIL: $name: expected exit $expected, got $actual" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

none="$(plan_json false false false false false)"
full="$(plan_json true true true true true)"
ui_only="$(plan_json false true false false false)"
expect_result "a plan with no job passes with every macOS job skipped" 0 "$none" skipped skipped skipped skipped
expect_result "a full run passes with every job passed" 0 "$full" success success success success
expect_result "a UI-only plan passes with its one job" 0 "$ui_only" skipped skipped success skipped
expect_result "a job the plan left out that ran fails" 1 "$ui_only" skipped success success skipped
expect_result "a planned job that was skipped fails" 1 "$ui_only" skipped skipped skipped skipped
expect_result "a planned job that failed fails" 1 "$full" success failure success success
expect_result "a cancelled job fails" 1 "$full" success success cancelled success
expect_result "a missing result fails" 1 "$full" success success success ""
expect_result "a failed detector fails" 1 "$full" success success success success failure
expect_result "a failed checks job fails" 1 "$full" success success success success success failure
expect_result "a missing checks job fails" 1 "$none" skipped skipped skipped skipped success ""
expect_result "a missing plan fails" 1 "" skipped skipped skipped skipped
expect_result "a malformed plan fails" 1 '{"package":"yes"}' skipped skipped skipped skipped
env CHANGES_RESULT=success CHECKS_RESULT=success PLAN="$ui_only" APP_RESULT=success PACKAGE_RESULT=skipped \
  SWIFTPM_RESULT=skipped GHOSTTY_OFFLINE_RESULT=skipped GITHUB_STEP_SUMMARY="$scratch/summary" \
  bash "$root/scripts/ci-result.sh" >/dev/null
if ! grep -qF "a subset of the tests" "$scratch/summary"; then
  echo "FAIL: the ci check's summary does not say which set ran" >&2
  exit 1
fi
echo "PASS: the ci check's summary says which set ran"

# Only an author who can write to the repo may spend money on GetMac, and the label that spends nothing
# wins. The answer must never reach the log, since the repo's membership is private.
cat >"$scratch/mac-gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" != "api repos/o/r/collaborators/someone/permission --jq .permission" ]]; then
  echo "unexpected: $*" >&2
  exit 1
fi
if [[ "$FAKE_ACCESS" == error ]]; then
  echo "HTTP 403" >&2
  exit 1
fi
echo "$FAKE_ACCESS"
EOF
chmod +x "$scratch/mac-gh"

expect_mac() {
  local name="$1" expected="$2" event="$3" access="$4" labels="$5" author="${6-someone}" log
  : >"$scratch/mac-output"
  log="$(CI_MAC_GH="$scratch/mac-gh" FAKE_ACCESS="$access" GITHUB_REPOSITORY=o/r GITHUB_EVENT_NAME="$event" \
    PR_AUTHOR="$author" PR_LABELS="$labels" GITHUB_OUTPUT="$scratch/mac-output" \
    bash "$root/scripts/ci-mac-choice.sh" 2>&1)"
  if [[ "$(cat "$scratch/mac-output")" != "mac=$expected" ]]; then
    echo "FAIL: $name: expected $expected, got $(cat "$scratch/mac-output")" >&2
    exit 1
  fi
  if [[ "$log" != "Chose whose Macs this run may use." ]]; then
    echo "FAIL: $name: the log says more than it may: $log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_mac "an author with write access may fall back to GetMac" auto pull_request write ""
expect_mac "an admin may fall back to GetMac" auto pull_request admin ""
expect_mac "a label sends a PR to GetMac" getmac pull_request write "bug ci/force-fallback"
expect_mac "a label keeps a PR on GitHub" github pull_request write "ci/no-fallback"
expect_mac "the no-fallback label wins over the force-fallback label" github pull_request write "ci/force-fallback ci/no-fallback"
expect_mac "a label that only contains the name does nothing" auto pull_request write "not-ci/force-fallback-yet"
expect_mac "an author with read access stays on GitHub" github pull_request read ""
expect_mac "a label cannot send an outside PR to GetMac" github pull_request read "ci/force-fallback"
expect_mac "an author with no access stays on GitHub" github pull_request none "ci/force-fallback"
expect_mac "a failed access check stays on GitHub" github pull_request error "ci/force-fallback"
expect_mac "an empty access answer stays on GitHub" github pull_request "" "ci/force-fallback"
expect_mac "a PR with no author stays on GitHub" github pull_request write "ci/force-fallback" ""
expect_mac "a push stays on GitHub" github push write "ci/force-fallback"
expect_mac "a manual run stays on GitHub" github workflow_dispatch write "ci/force-fallback"

# Each job that can use GetMac must choose its machine the same way, or one could spend money when the
# others would not.
getmac_lines="$(grep -F getmac-tahoe-rc "$root/.github/workflows/ci.yml" | sort | uniq -c | sed 's/^ *//')"
if [[ "$getmac_lines" != "3     runs-on: \${{ (needs.changes.outputs.mac == 'getmac' || (needs.changes.outputs.mac == 'auto' && github.run_attempt == 5)) && 'getmac-tahoe-rc' || 'macos-26' }}" ]]; then
  echo "FAIL: ci.yml's GetMac jobs do not all choose their machine the same way: $getmac_lines" >&2
  exit 1
fi
echo "PASS: ci.yml's three GetMac jobs choose their machine the same way"

# UI tests need a desktop that nothing covers. These fakes stand in for macOS's tools, and the fake
# launchctl runs the agent at once.
desktop_bin="$scratch/desktop-bin"
mkdir -p "$desktop_bin"
printf '#!/usr/bin/env bash\nbash "$(dirname "$3")/run.sh" >/dev/null 2>&1\nexit 0\n' >"$desktop_bin/launchctl"
printf '#!/usr/bin/env bash\necho "\"CFBundleIdentifier\"=\"$FAKE_FRONT\""\n' >"$desktop_bin/lsappinfo"
printf '#!/usr/bin/env bash\n[[ "$*" == *"Setup Assistant"* && -n "$FAKE_SETUP" ]]\n' >"$desktop_bin/pgrep"
printf '#!/usr/bin/env bash\nexit 0\n' | tee "$desktop_bin/killall" >"$desktop_bin/sleep"
chmod +x "$desktop_bin"/*

expect_desktop() {
  local name="$1" front="$2" setup="$3" expected="$4" status=0 ran
  rm -f "$scratch/desktop-ran"
  PATH="$desktop_bin:$PATH" FAKE_FRONT="$front" FAKE_SETUP="$setup" \
    bash "$root/scripts/run-in-desktop-session.sh" bash -c "touch '$scratch/desktop-ran'; exit 7" \
    >/dev/null 2>&1 || status=$?
  ran=1
  if [[ -e "$scratch/desktop-ran" ]]; then ran=7; fi
  if [[ "$status" != "$expected" || "$ran" != "$expected" ]]; then
    echo "FAIL: $name: expected status $expected, got $status" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_desktop "UI tests start with Finder in front, and their status comes back" com.apple.finder "" 7
expect_desktop "UI tests start with the accessibility helper in front" com.apple.AccessibilityUIServer "" 7
expect_desktop "UI tests do not start with another app in front" com.apple.SetupAssistant "" 1
expect_desktop "UI tests do not start while Setup Assistant stays up" com.apple.finder yes 1

# The rerun check reads four answers from GitHub and may then rerun a run. This fake applies the
# script's own filters like the one above, and records a rerun instead of asking for one.
rerun_gh="$scratch/rerun-gh"
cat >"$rerun_gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1 $2" == "run rerun" ]]; then
  echo "$*" >>"$FAKE_RERUNS"
  exit 0
fi
[[ "$1" == api && "$3" == --jq ]] || exit 2
case "$2" in
  */actions/runs/7) body="$FAKE_RUN" ;;
  # GitHub names no PR for a commit while its PR is open from a fork.
  */commits/*/pulls) body='[]' ;;
  */pulls\?state=open\&per_page=100) body="$FAKE_PULLS" ;;
  */commits/main) body="$FAKE_BRANCH" ;;
  */actions/runs/7/attempts/*/jobs\?per_page=100) body="$FAKE_JOBS" ;;
  */check-runs/*/annotations) body="$FAKE_NOTES" ;;
  *) exit 2 ;;
esac
[[ "$body" != fail ]] || exit 1
printf '%s' "$body" | jq -r "$4"
FAKE
chmod +x "$rerun_gh"

rerun_run() {
  printf '{"status":"%s","run_attempt":%s,"event":"%s","head_sha":"abc","head_branch":"main"}' "$1" "$2" "$3"
}

rerun_job() {
  printf '{"id":%s,"name":"%s","conclusion":"%s","runner_id":%s,"steps":%s}' "$1" "$2" "$3" "$4" "$5"
}

expect_rerun() {
  local name="$1" expected="$2" attempt="$3" run="$4" pulls="$5" branch="$6" jobs="$7" notes="$8" actual=no
  : >"$scratch/reruns"
  if ! GITHUB_REPOSITORY=example/repo RUN_ID=7 RUN_ATTEMPT="$attempt" CI_RERUN_GH="$rerun_gh" \
    FAKE_RERUNS="$scratch/reruns" FAKE_RUN="$run" FAKE_PULLS="$pulls" FAKE_BRANCH="$branch" \
    FAKE_JOBS="$jobs" FAKE_NOTES="$notes" \
    bash "$root/scripts/ci-rerun-unstarted.sh" >"$scratch/log" 2>&1; then
    echo "FAIL: $name: the script failed" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  if [[ "$(cat "$scratch/reruns")" == "run rerun 7 --failed --repo example/repo" ]]; then actual=yes; fi
  if [[ "$actual" != "$expected" ]]; then
    echo "FAIL: $name: expected rerun=$expected, got $actual" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

pr_run="$(rerun_run completed 1 pull_request)"
push_run="$(rerun_run completed 1 push)"
open_pr='[{"state":"open","head":{"sha":"abc"}}]'
main_head='{"sha":"abc"}'
passed_job="$(rerun_job 1 changes success 5 '[{}]')"
ci_job="$(rerun_job 2 ci failure 6 '[{}]')"
unstarted="$(rerun_job 3 'app (0)' cancelled 0 '[]')"
unstarted_jobs="{\"jobs\":[$passed_job,$unstarted,$(rerun_job 4 'app (1)' cancelled 0 '[]'),$ci_job]}"
no_runner='[{"message":"The job was not acquired by Runner of type hosted even after multiple attempts"}]'

expect_rerun "jobs no runner took are rerun" yes 1 "$pr_run" "$open_pr" fail "$unstarted_jobs" "$no_runner"
expect_rerun "a push to main is rerun" yes 1 "$push_run" fail "$main_head" "$unstarted_jobs" "$no_runner"
expect_rerun "a real failure beside them is not rerun" no 1 "$pr_run" "$open_pr" fail \
  "{\"jobs\":[$unstarted,$(rerun_job 5 'app (2)' failure 9 '[{}]'),$ci_job]}" "$no_runner"
expect_rerun "a job cancelled while it ran is not rerun" no 1 "$pr_run" "$open_pr" fail \
  "{\"jobs\":[$(rerun_job 5 'app (2)' cancelled 9 '[{}]'),$ci_job]}" "$no_runner"
expect_rerun "a queued job cancelled by a newer push is not rerun" no 1 "$pr_run" "$open_pr" fail \
  "$unstarted_jobs" '[{"message":"Canceling since a higher priority waiting request exists"}]'
expect_rerun "a failure of ci alone is not rerun" no 1 "$pr_run" "$open_pr" fail \
  "{\"jobs\":[$passed_job,$ci_job]}" "$no_runner"
expect_rerun "an old head of a PR is not rerun" no 1 "$pr_run" '[{"state":"open","head":{"sha":"def"}}]' fail \
  "$unstarted_jobs" "$no_runner"
expect_rerun "a closed PR is not rerun" no 1 "$pr_run" '[]' fail \
  "$unstarted_jobs" "$no_runner"
expect_rerun "an old head of main is not rerun" no 1 "$push_run" fail '{"sha":"def"}' "$unstarted_jobs" "$no_runner"
expect_rerun "a run already rerun is left alone" no 1 "$(rerun_run queued 2 pull_request)" "$open_pr" fail \
  "$unstarted_jobs" "$no_runner"
expect_rerun "the last allowed attempt is not rerun" no 15 "$(rerun_run completed 15 pull_request)" "$open_pr" fail \
  "$unstarted_jobs" "$no_runner"
expect_rerun "an unreadable run is not rerun" no 1 fail "$open_pr" fail "$unstarted_jobs" "$no_runner"
expect_rerun "an unreadable PR is not rerun" no 1 "$pr_run" fail fail "$unstarted_jobs" "$no_runner"
expect_rerun "an unreadable branch is not rerun" no 1 "$push_run" fail fail "$unstarted_jobs" "$no_runner"
expect_rerun "an unreadable job list is not rerun" no 1 "$pr_run" "$open_pr" fail fail "$no_runner"
expect_rerun "an unreadable cancellation is not rerun" no 1 "$pr_run" "$open_pr" fail "$unstarted_jobs" fail

# The nightly run keeps going after main moves on, and reruns a job no runner took beside a failed job,
# one job at a time, leaving the failed one alone. This fake answers for the run, each attempt's jobs,
# and the one job whose first listing carries the message.
nightly_gh="$scratch/nightly-rerun-gh"
cat >"$nightly_gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1 $2" == "run rerun" ]]; then
  echo "$*" >>"$FAKE_RERUNS"
  exit 0
fi
[[ "$1" == api && "$3" == --jq ]] || exit 2
case "$2" in
  */actions/runs/7) body="$FAKE_RUN" ;;
  */actions/runs/7/attempts/"$RUN_ATTEMPT"/jobs\?per_page=100) body="$FAKE_JOBS" ;;
  */actions/runs/7/attempts/*/jobs\?per_page=100) body="$FAKE_FIRST" ;;
  */pulls\?state=open\&per_page=100) body='[]' ;;
  */commits/main) body='{"sha":"def"}' ;;
  */check-runs/*/annotations)
    id="${2%/annotations}"
    body='[]'
    [[ "${id##*/}" != "$FAKE_NOTED" ]] || body='[{"message":"The job was not acquired by Runner of type hosted even after multiple attempts"}]'
    ;;
  *) exit 2 ;;
esac
printf '%s' "$body" | jq -r "$4"
FAKE
chmod +x "$nightly_gh"

nightly_run() {
  local event="${2:-schedule}" repository="${3:-example/repo}"
  printf '{"status":"completed","run_attempt":%s,"event":"%s","head_sha":"abc","head_branch":"main","path":".github/workflows/nightly.yml","head_repository":{"full_name":"%s"}}' \
    "$1" "$event" "$repository"
}

nightly_job() {
  printf '{"id":%s,"name":"%s","conclusion":"%s","runner_id":%s,"steps":%s,"started_at":"2026-12-01T00:00:00Z","completed_at":"2026-12-01T00:15:00Z"}' "$1" "$2" "$3" "$4" "$5"
}

expect_nightly_rerun() {
  local name="$1" expected="$2" settled="$3" attempt="$4" first="$5" jobs="$6" noted="$7"
  : >"$scratch/reruns"
  : >"$scratch/settled"
  if ! GITHUB_REPOSITORY=example/repo RUN_ID=7 RUN_ATTEMPT="$attempt" CI_RERUN_GH="$nightly_gh" \
    GITHUB_OUTPUT="$scratch/settled" FAKE_RERUNS="$scratch/reruns" FAKE_RUN="$(nightly_run "$attempt")" \
    FAKE_FIRST="$first" FAKE_JOBS="$jobs" FAKE_NOTED="$noted" \
    bash "$root/scripts/ci-rerun-unstarted.sh" >"$scratch/log" 2>&1 ||
    [[ "$(cat "$scratch/reruns")" != "$expected" || "$(cat "$scratch/settled")" != "settled=$settled" ]]; then
    echo "FAIL: $name: expected rerun \"$expected\" and settled=$settled, got \"$(cat "$scratch/reruns")\" and $(cat "$scratch/settled")" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

gathering="$(nightly_job 2 'full / ci' failure 6 '[{}]')"
failed_full="$(nightly_job 5 'full / package (0)' failure 9 '[{}]')"
unstarted_full="$(nightly_job 6 'full / app (1)' cancelled 0 '[]')"

expect_nightly_rerun "a nightly run's unstarted jobs are rerun after main moved on" \
  "run rerun 7 --failed --repo example/repo" false 1 "" "{\"jobs\":[$unstarted_full,$gathering]}" 6
expect_nightly_rerun "a nightly run reruns one unstarted job beside a failed one, and not the failed one" \
  "run rerun --job 6 --repo example/repo" false 1 "" "{\"jobs\":[$failed_full,$unstarted_full,$gathering]}" 6
expect_nightly_rerun "a job a rerun carried over is judged by its first listing's message" \
  "run rerun --job 16 --repo example/repo" false 2 "{\"jobs\":[$unstarted_full]}" \
  "{\"jobs\":[$failed_full,$(nightly_job 16 'full / app (1)' cancelled 0 '[]')]}" 6
expect_nightly_rerun "a nightly run with only a failed job is settled" "" true 1 "" \
  "{\"jobs\":[$failed_full,$gathering,$(nightly_job 9 full-pass skipped 0 '[]')]}" 6
expect_nightly_rerun "a nightly run at its limit of attempts is settled, so its report shows the jobs" "" true 30 "" \
  "{\"jobs\":[$unstarted_full]}" 6

# A run that only claims to be the nightly one is not rerun as one. A pull request can add a workflow
# of that name, from a fork or from a branch of this repository, and name its branch main.
expect_untrusted_nightly() {
  local name="$1" event="$2" repository="$3"
  : >"$scratch/reruns"
  GITHUB_REPOSITORY=example/repo RUN_ID=7 RUN_ATTEMPT=1 CI_RERUN_GH="$nightly_gh" GITHUB_OUTPUT=/dev/null \
    FAKE_RERUNS="$scratch/reruns" FAKE_RUN="$(nightly_run 1 "$event" "$repository")" FAKE_FIRST="" \
    FAKE_JOBS="{\"jobs\":[$failed_full,$unstarted_full,$gathering]}" FAKE_NOTED=6 \
    bash "$root/scripts/ci-rerun-unstarted.sh" >"$scratch/log" 2>&1 || true
  if [[ -s "$scratch/reruns" ]]; then
    echo "FAIL: $name: it was rerun: $(cat "$scratch/reruns")" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_untrusted_nightly "a fork's run named nightly is not rerun as the nightly run" pull_request stranger/repo
expect_untrusted_nightly "a fork's scheduled run is not rerun as the nightly run" schedule stranger/repo
expect_untrusted_nightly "a pull request's run of the nightly file is not rerun as the nightly run" pull_request example/repo

# A rerun that gh refuses still ends in a report.
refusing_gh="$scratch/refusing-gh"
sed 's/^  exit 0$/  exit 1/' "$nightly_gh" >"$refusing_gh"
chmod +x "$refusing_gh"
: >"$scratch/settled"
: >"$scratch/reruns"
if ! GITHUB_REPOSITORY=example/repo RUN_ID=7 RUN_ATTEMPT=1 CI_RERUN_GH="$refusing_gh" \
  GITHUB_OUTPUT="$scratch/settled" FAKE_RERUNS="$scratch/reruns" FAKE_RUN="$(nightly_run 1)" FAKE_FIRST="" \
  FAKE_JOBS="{\"jobs\":[$unstarted_full]}" FAKE_NOTED=6 \
  bash "$root/scripts/ci-rerun-unstarted.sh" >"$scratch/log" 2>&1 ||
  [[ "$(cat "$scratch/settled")" != "settled=true" ]]; then
  echo "FAIL: a refused rerun of the nightly run leaves it unreported" >&2
  cat "$scratch/log" "$scratch/settled" >&2
  exit 1
fi
echo "PASS: a refused rerun of the nightly run is still reported"

# Only the job that reports may write an issue, and only for a run of this repository's own schedule or
# hand start.
rerun_yml="$root/.github/workflows/rerun-unstarted.yml"
report_block="$(awk '/^  report:$/ { on = 1; next } on && /^  [^ ]/ { exit } on' "$rerun_yml")"
if [[ "$(grep -c 'issues: write' "$rerun_yml")" != 1 ]] || ! grep -qF 'issues: write' <<<"$report_block" ||
  ! grep -qF "github.event.workflow_run.path == '.github/workflows/nightly.yml'" <<<"$report_block" ||
  ! grep -qF "github.event.workflow_run.head_repository.full_name == github.repository" <<<"$report_block" ||
  ! grep -qF "github.event.workflow_run.event == 'schedule' || github.event.workflow_run.event == 'workflow_dispatch'" <<<"$report_block" ||
  grep -qF 'actions: write' <<<"$report_block"; then
  echo "FAIL: a job that handles an untrusted run can write an issue" >&2
  exit 1
fi
echo "PASS: only the report of a trusted nightly run holds the permission to write an issue"

# A pull request's run keeps its rule: a failure beside an unstarted job leaves the run alone.
if ! grep -qF 'workflows: [ci, nightly]' "$root/.github/workflows/rerun-unstarted.yml" ||
  ! grep -qF "needs.rerun.outputs.settled == 'true'" "$root/.github/workflows/rerun-unstarted.yml"; then
  echo "FAIL: the rerun workflow does not report the nightly run once its reruns stop" >&2
  exit 1
fi
echo "PASS: the nightly run is reported once its reruns stop"

# The nightly workflow's own guarantees: a schedule and a hand-started run, a concurrency group a push
# does not share, and a full-pass job that needs every job of the ci workflow.
nightly_yml="$root/.github/workflows/nightly.yml"
if ! grep -qF -- '- cron:' "$nightly_yml" || ! grep -qF 'workflow_dispatch:' "$nightly_yml" ||
  ! grep -qF 'group: nightly' "$nightly_yml" || ! grep -qF 'uses: ./.github/workflows/ci.yml' "$nightly_yml" ||
  ! grep -qF "if: \${{ !cancelled() && needs.full.result == 'success' && github.ref == 'refs/heads/main' }}" "$nightly_yml" ||
  ! grep -qF 'group: ${{ github.workflow }}-${{ github.ref }}' "$root/.github/workflows/ci.yml" ||
  grep -qF 'full-pass' "$root/.github/workflows/ci.yml"; then
  echo "FAIL: the nightly workflow lacks its schedule, its manual start, its group, or its full-pass record" >&2
  exit 1
fi
echo "PASS: the nightly run starts on a schedule or by hand, apart from pushes, and alone records a full pass"

decide_block="$(awk '/^  decide:$/ { on = 1; next } on && /^  [^ ]/ { exit } on' "$nightly_yml")"
if ! grep -qF 'actions: read' <<<"$decide_block" || ! grep -qF 'checks: read' <<<"$decide_block"; then
  echo "FAIL: the decide job cannot read the runs and checks a full pass is made of" >&2
  exit 1
fi
echo "PASS: the decide job may read the runs and checks a full pass is made of"

# The nightly run's decision, report, and warning read GitHub through a fake that serves one file per
# endpoint and records each write.
nightly="$scratch/nightly"
mkdir -p "$nightly"
cat >"$scratch/nightly-gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == api ]] || exit 2
[[ "$2" != --help ]] || exit 0
path="${2#repos/example/repo/}"
case "$*" in
  *" -X "*)
    echo "$path ${*:3}" >>"$FAKE_NIGHTLY/writes"
    exit 0
    ;;
esac
case "$path" in
  commits/main) file=main.json ;;
  commits/*/check-runs\?*) sha="${path#commits/}"; file="checks-${sha%%/*}.json" ;;
  actions/workflows/nightly.yml/runs\?*event=schedule*) file=runs.json ;;
  actions/workflows/nightly.yml/runs\?*event=workflow_dispatch*)
    file=dispatch-runs.json
    [[ -f "$FAKE_NIGHTLY/$file" ]] || { echo '{"workflow_runs":[]}'; exit 0; }
    ;;
  actions/workflows/nightly.yml/runs\?*)
    file=unfiltered-runs.json
    [[ -f "$FAKE_NIGHTLY/$file" ]] || file=runs.json
    ;;
  issues\?*) file=issues.json ;;
  actions/runs/*/attempts/*/jobs\?*) file=jobs.json ;;
  actions/runs/*) file=run.json ;;
  actions/jobs/*/logs) file=log.txt ;;
  compare/*\&page=*)
    file="compare-${path##*page=}.json"
    [[ -f "$FAKE_NIGHTLY/$file" ]] || { echo '{"total_commits":0,"commits":[]}'; exit 0; }
    ;;
  commits\?*\&page=*)
    file="commits-${path##*page=}.json"
    [[ -f "$FAKE_NIGHTLY/$file" ]] || { echo '[]'; exit 0; }
    ;;
  *) exit 2 ;;
esac
[[ -f "$FAKE_NIGHTLY/$file" ]] || exit 1
cat "$FAKE_NIGHTLY/$file"
FAKE
chmod +x "$scratch/nightly-gh"

nightly_script() {
  env -u GITHUB_STEP_SUMMARY -u GITHUB_OUTPUT CI_NIGHTLY_GH="$scratch/nightly-gh" FAKE_NIGHTLY="$nightly" \
    GITHUB_REPOSITORY=example/repo "$@" >"$scratch/log" 2>&1
}

check_runs() {
  local conclusion="$1" completed="${2:-2026-12-01T00:00:00Z}"
  printf '{"check_runs":[{"conclusion":"%s","completed_at":"%s"}]}' "$conclusion" "$completed"
}

expect_log() {
  local name="$1" text="$2" absent="${3:-}"
  if ! grep -qF -- "$text" "$scratch/log" || { [[ -n "$absent" ]] && grep -qF -- "$absent" "$scratch/log"; }; then
    echo "FAIL: $name: expected \"$text\"${absent:+ and no \"$absent\"}" >&2
    cat "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

decide_is() {
  local name="$1" expected="$2" ref="$3"
  nightly_script HEAD_SHA=abc HEAD_REF="$ref" python3 "$root/scripts/ci-nightly.py" decide
  expect_log "$name" "run=$expected"
}

# The nightly workflow's successful runs of main, newest first. Each argument is a head commit, or a
# head commit and the repository it came from.
runs_json() {
  local separator="" head repository
  printf '{"workflow_runs":['
  for head in "$@"; do
    repository=example/repo
    [[ "$head" != *:* ]] || repository="${head#*:}"
    printf '%s{"head_sha":"%s","event":"schedule","conclusion":"success","created_at":"2026-11-30T00:00:00Z","path":".github/workflows/nightly.yml","head_repository":{"full_name":"%s"}}' \
      "$separator" "${head%%:*}" "$repository"
    separator=,
  done
  printf ']}'
}

runs_json abc >"$nightly/runs.json"
check_runs success >"$nightly/checks-abc.json"
decide_is "the nightly run skips a commit that already passed in full" false refs/heads/main
decide_is "a run of another branch is not skipped by main's record" true refs/heads/topic
check_runs skipped >"$nightly/checks-abc.json"
decide_is "a commit whose full pass was skipped runs" true refs/heads/main
rm "$nightly/checks-abc.json"
decide_is "an unreadable record runs the tests" true refs/heads/main

# A fork's pull request can add a job named full-pass, and its check run lands on the fork's head
# commit. So the check counts only beside a nightly run of this repository that passed that commit.
check_runs success >"$nightly/checks-abc.json"
runs_json >"$nightly/runs.json"
decide_is "a full-pass check with no nightly run behind it does not skip the commit" true refs/heads/main
runs_json old >"$nightly/runs.json"
decide_is "a nightly run of another commit does not stand behind the check" true refs/heads/main
runs_json abc:stranger/repo >"$nightly/runs.json"
decide_is "a fork's run does not stand behind the check" true refs/heads/main
runs_json abc | sed 's/"conclusion":"success"/"conclusion":null/' >"$nightly/runs.json"
decide_is "the nightly run that is deciding does not stand behind the check" true refs/heads/main
runs_json >"$nightly/runs.json"
runs_json abc | sed 's/"schedule"/"workflow_dispatch"/' >"$nightly/dispatch-runs.json"
decide_is "a passed run started by hand stands behind the check" false refs/heads/main
rm "$nightly/dispatch-runs.json" "$nightly/checks-abc.json"

report_nightly() {
  : >"$nightly/writes"
  nightly_script RUN_ID=7 RUN_ATTEMPT=2 python3 "$root/scripts/ci-nightly.py" report || {
    echo "FAIL: the nightly report exited with an error" >&2
    cat "$scratch/log" >&2
    exit 1
  }
}

expect_writes() {
  local name="$1" text="$2" absent="${3:-}"
  if ! grep -qF -- "$text" "$nightly/writes" || { [[ -n "$absent" ]] && grep -qF -- "$absent" "$nightly/writes"; }; then
    echo "FAIL: $name: expected a write with \"$text\"${absent:+ and none with \"$absent\"}" >&2
    cat "$nightly/writes" "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_no_write() {
  local name="$1"
  if [[ -s "$nightly/writes" ]]; then
    echo "FAIL: $name: it wrote to GitHub" >&2
    cat "$nightly/writes" "$scratch/log" >&2
    exit 1
  fi
  echo "PASS: $name"
}

run_json() {
  local event="${1:-schedule}" repository="${2:-example/repo}" path="${3:-.github/workflows/nightly.yml}"
  printf '{"status":"completed","run_attempt":2,"head_branch":"main","head_sha":"abc","html_url":"https://example.invalid/runs/7","event":"%s","path":"%s","head_repository":{"full_name":"%s"}}' \
    "$event" "$path" "$repository"
}

report_job() {
  printf '{"id":%s,"name":"%s","conclusion":"%s","runner_id":%s,"steps":%s}' "$1" "$2" "$3" "$4" "$5"
}

run_json >"$nightly/run.json"
printf '[]' >"$nightly/issues.json"
runs_json old >"$nightly/runs.json"
check_runs success 2026-11-30T00:00:00Z >"$nightly/checks-old.json"
# A commit as GitHub lists it. Arguments: its message and its number of parents.
commit_json() {
  local parents='{}'
  [[ "$2" == 1 ]] || parents='{},{}'
  printf '{"parents":[%s],"commit":{"message":"%s"}}' "$parents" "$1"
}
printf '{"total_commits":4,"commits":[%s,%s]}' "$(commit_json 'An inner commit' 1)" \
  "$(commit_json 'Another inner commit' 1)" >"$nightly/compare-1.json"
printf '{"total_commits":4,"commits":[%s,%s]}' \
  "$(commit_json 'Merge pull request #12 from example/topic\n\nAdd the fixture' 2)" \
  "$(commit_json 'Squash the other fixture (#13)\n\nBody.' 1)" >"$nightly/compare-2.json"
printf "2026-12-01T00:00:00Z Test Case '-[FooModule.FooTests testA]' failed (1.000 seconds).\n" >"$nightly/log.txt"
printf '{"jobs":[%s,%s,%s,%s]}' \
  "$(report_job 1 'full / package (0)' failure 9 '[{}]')" "$(report_job 2 'full / app (1)' cancelled 0 '[]')" \
  "$(report_job 3 'full / ci' failure 9 '[{}]')" "$(report_job 4 full-pass skipped 0 '[]')" >"$nightly/jobs.json"

report_nightly
expect_writes "a failed full run opens one issue" "issues -X POST -f title=The nightly full run of main failed"
expect_writes "the issue names the failing test" "FooTests/testA"
expect_writes "the issue names the job that never ran" "Jobs that never ran"
expect_writes "the issue names the merges since the last full pass" "#12 Add the fixture"
expect_writes "the issue names a squashed pull request, from any page" "#13 Squash the other fixture"
expect_writes "the issue leaves out a merged branch's own commits" "#12 Add the fixture" "inner commit"
expect_writes "a whole list is not called cut" "#12 Add the fixture" "list is cut"

# A range longer than GitHub hands over says so.
printf '{"total_commits":900,"commits":[%s]}' "$(commit_json 'Squash the other fixture (#13)' 1)" \
  >"$nightly/compare-1.json"
rm "$nightly/compare-2.json"
report_nightly
expect_writes "a list GitHub did not hand over whole says it is cut" "1 of 900 commits, so the list is cut"

# With no full pass yet, the newest merges of main are named.
runs_json >"$nightly/runs.json"
printf '[%s,%s]' "$(commit_json 'An inner commit' 1)" \
  "$(commit_json 'Merge pull request #14 from example/topic\n\nThe newest change' 2)" >"$nightly/commits-1.json"
report_nightly
expect_writes "with no full pass the issue still names merges" "#14 The newest change" "inner commit"
expect_writes "with no full pass the issue says how far back it looked" "among the newest 2 commits"
runs_json old >"$nightly/runs.json"

issue_with() {
  printf '[{"number":5,"title":"The nightly full run of main failed","html_url":"https://example.invalid/issues/5","body":"%s<!-- nightly-state %s -->"}]' \
    "${2:-}" "$1"
}

# A pull request's title lands in the body above the state, so one that quotes the state's marker must
# neither replace the state nor stand in for it.
forged='<!-- nightly-state {\"tests\":[],\"jobs\":[],\"never_ran\":[]} -->'
cp "$nightly/compare-1.json" "$nightly/compare-1.saved"
printf '{"total_commits":1,"commits":[%s]}' "$(commit_json "Fix the thing $forged (#15)" 1)" >"$nightly/compare-1.json"
report_nightly
expect_writes "a title that quotes the state marker is named" "#15 Fix the thing"
if [[ "$(grep -o '<!-- nightly-state' "$nightly/writes" | wc -l | tr -d ' ')" != 1 ]]; then
  echo "FAIL: a title's quoted marker reaches the issue as a second marker" >&2
  cat "$nightly/writes" >&2
  exit 1
fi
echo "PASS: a title cannot add a state marker to the issue"
mv "$nightly/compare-1.saved" "$nightly/compare-1.json"

issue_with '{\"tests\":[\"BarTests/testB\"],\"jobs\":[],\"never_ran\":[]}' \
  'A title <!-- nightly-state {\"tests\":[],\"jobs\":[],\"never_ran\":[]} --> in an older body.' >"$nightly/issues.json"
printf '{"jobs":[%s,%s]}' "$(report_job 1 'full / package (0)' success 9 '[{}]')" \
  "$(report_job 4 full-pass success 9 '[{}]')" >"$nightly/jobs.saved"
mv "$nightly/jobs.json" "$nightly/jobs.failed"
mv "$nightly/jobs.saved" "$nightly/jobs.json"
report_nightly
expect_writes "the state is the last marker, so a quoted one cannot close the issue" "issues/5/comments" "state=closed"
mv "$nightly/jobs.failed" "$nightly/jobs.json"

issue_with '{\"tests\":[\"BarTests/testB\"],\"jobs\":[],\"never_ran\":[]}' >"$nightly/issues.json"
report_nightly
expect_writes "a later failure updates the same issue" "issues/5 -X PATCH" "issues -X POST"
expect_writes "the update keeps the earlier failing test" "BarTests/testB"

printf '{"jobs":[%s,%s]}' "$(report_job 1 'full / package (0)' success 9 '[{}]')" \
  "$(report_job 4 full-pass success 9 '[{}]')" >"$nightly/jobs.json"
failed_body='The newest nightly full run of main did not pass: https://example.invalid/runs/3 at bad.\n\n## Jobs that never ran\n\n- `full / app (1)`\n\n## Merges since the last full pass\n\nThe culprit merge (#11)\n\n'
issue_with '{\"tests\":[\"BarTests/testB\"],\"jobs\":[],\"never_ran\":[\"full / app (1)\"]}' "$failed_body" \
  >"$nightly/issues.json"
report_nightly
expect_writes "a later pass keeps an issue that holds a failed test open" "issues/5 -X PATCH" "state=closed"
expect_writes "a later pass clears the jobs that never ran" '"never_ran": []' "Jobs that never ran"
expect_writes "a later pass keeps the failing run's link" "did not pass: https://example.invalid/runs/3 at bad."
expect_writes "a later pass keeps the merges that failed" "The culprit merge (#11)" "did not pass: https://example.invalid/runs/7"

printf '[{"number":5,"title":"The nightly full run of main failed","html_url":"https://example.invalid/issues/5","body":"Edited by hand."}]' \
  >"$nightly/issues.json"
report_nightly
expect_writes "a later pass leaves an issue it cannot read open" "issues/5/comments" "state=closed"

issue_with '{\"tests\":[],\"jobs\":[],\"never_ran\":[\"full / app (1)\"]}' >"$nightly/issues.json"
report_nightly
expect_writes "a later pass closes an issue that held only jobs that never ran" "issues/5 -X PATCH -f state=closed"

printf '[]' >"$nightly/issues.json"
report_nightly
expect_no_write "a passing run with no issue writes nothing"

printf '{"jobs":[%s]}' "$(report_job 1 decide success 9 '[{}]')" >"$nightly/jobs.json"
report_nightly
expect_no_write "a run that skipped a passed commit writes nothing"

printf '{"jobs":[%s]}' "$(report_job 1 decide failure 9 '[{}]')" >"$nightly/jobs.json"
report_nightly
expect_writes "a run whose decision failed opens the issue" "issues -X POST"
expect_writes "the issue says how to run it again" "Start the \`nightly\` workflow by hand"

printf '{"jobs":[%s,%s]}' "$(report_job 1 'full / package (0)' failure 9 '[{}]')" \
  "$(report_job 4 full-pass success 9 '[{}]')" >"$nightly/jobs.json"
issue_with '{\"tests\":[],\"jobs\":[],\"never_ran\":[\"full / app (1)\"]}' >"$nightly/issues.json"
for untrusted in "pull_request stranger/repo" "schedule stranger/repo" "pull_request example/repo" \
  "schedule example/repo .github/workflows/other.yml"; do
  # shellcheck disable=SC2086
  run_json $untrusted >"$nightly/run.json"
  report_nightly
  expect_no_write "an untrusted run ($untrusted) writes and clears nothing"
done
run_json >"$nightly/run.json"
printf '[]' >"$nightly/issues.json"

warn_nightly() {
  nightly_script python3 "$root/scripts/ci-nightly.py" warn || {
    echo "FAIL: the warning exited with an error, so it could block a pull request" >&2
    exit 1
  }
}

printf '{"sha":"abc"}' >"$nightly/main.json"
issue_with '{}' >"$nightly/issues.json"
warn_nightly
expect_log "a pull request warns while the issue is open" "::warning title=Nightly full run::The nightly full run of main is failing"
printf '[]' >"$nightly/issues.json"
check_runs success 2020-01-01T00:00:00Z >"$nightly/checks-abc.json"
runs_json abc >"$nightly/runs.json"
warn_nightly
expect_log "no warning while main's newest commit has a full pass, however old" "in order" "::warning"
runs_json old >"$nightly/runs.json"
rm "$nightly/checks-abc.json"
printf '{"check_runs":[]}' >"$nightly/checks-abc.json"
check_runs success 2020-01-01T00:00:00Z >"$nightly/checks-old.json"
warn_nightly
expect_log "an overdue full pass warns" "The nightly run is overdue"
check_runs success "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$nightly/checks-old.json"
warn_nightly
expect_log "a recent full pass warns of nothing" "in order" "::warning"
runs_json forged:stranger/repo >"$nightly/runs.json"
check_runs success "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$nightly/checks-forged.json"
warn_nightly
expect_log "a fork's run never counts as a full pass" "No full run of main has passed yet"

# A fork's pull request can list successful runs under the nightly workflow. A page of them must not
# hide the run of this repository's own schedule.
runs_json old >"$nightly/runs.json"
check_runs success "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$nightly/checks-old.json"
python3 - >"$nightly/unfiltered-runs.json" <<'PY'
import json
fork = {"head_sha": "forged", "event": "pull_request", "created_at": "2026-12-01T00:00:00Z",
        "path": ".github/workflows/nightly.yml", "head_repository": {"full_name": "stranger/repo"}}
print(json.dumps({"workflow_runs": [fork] * 30}))
PY
warn_nightly
expect_log "a page of a fork's runs does not hide the nightly run's own pass" "in order" "::warning"
rm "$nightly/unfiltered-runs.json"

# A run started by hand counts like a scheduled one, and the newer of the two is the last pass.
check_runs success 2020-01-01T00:00:00Z >"$nightly/checks-old.json"
runs_json hand | sed -e 's/"schedule"/"workflow_dispatch"/' -e 's/2026-11-30/2026-12-02/' >"$nightly/dispatch-runs.json"
check_runs success "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$nightly/checks-hand.json"
warn_nightly
expect_log "a newer run started by hand is the last full pass" "in order" "::warning"
rm "$nightly/dispatch-runs.json" "$nightly/checks-hand.json"
runs_json >"$nightly/runs.json"
warn_nightly
expect_log "no full pass yet warns" "No full run of main has passed yet"
rm "$nightly/issues.json"
warn_nightly
expect_log "an unreadable state never blocks" "::notice"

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

# The proof covers the Ghostty patches' own tests too. A run that recorded it without them would skip
# them for every later run.
steps_before_proof="$(sed -n '/^  ghostty-offline:$/,/- name: Record the proof/p' "$root/.github/workflows/ci.yml" |
  sed -n 's/^        run: //p')"
for command in "make ghostty-offline-check" "make test-ghostty-patches"; do
  if ! grep -qxF "$command" <<<"$steps_before_proof"; then
    echo "FAIL: the offline job records its proof without running $command" >&2
    exit 1
  fi
done
echo "PASS: the offline job rebuilds and runs the patch tests before it records the proof"

rm "$proof/ghostty.pin"
if proof_key "${image[@]}" >/dev/null 2>&1 && [[ -n "$(proof_key "${image[@]}" 2>/dev/null)" ]]; then
  echo "FAIL: a missing input still produced a key" >&2
  exit 1
fi
echo "PASS: a missing input produces no key"

# The after-run list of reached processes parses testmanagerd's compact log lines. The fixtures copy
# the shapes of a real run's lines, from the run on 2026-12-17 that reached Control Center, Chrome,
# and WezTerm. They add the runner's own marks, which that run predates.
reach="$scratch/reach"
reach_products="$reach/Build/Products"
reach_runner="$reach_products/Debug/uniterm UITests-Runner.app"
reach_app="$reach_products/Debug/uniterm.app"
mkdir -p "$reach_runner" "$reach_app"

reach_mark() {
  printf '2026-12-17 %s Df uniterm UITests-Runner[%s:13cf6580] [dev.uniterm.uitests:test-marks] %s\n' "$1" "$2" "$3"
}

reach_endpoint() {
  printf '2026-12-17 %s Df testmanagerd[95534:13cf9c38] [com.apple.dt.xctest:Default] Test session <XCTestSession: 0xb06cfa3e0> pid %s requested endpoint for process with pid %s, preferredBackendPath /System/Library/PrivateFrameworks/XCTAutomationSupport.framework\n' \
    "$1" "$2" "$3"
}

# Arguments: time, runner pid, bundle ID with its path as testmanagerd joins them, process name, pid,
# and the activation policy, accessory unless given. testmanagerd names the policy only when it is not
# regular, so a regular app's line has none, as in the real log.
reach_session() {
  local policy=" activation policy: ${6:-accessory}"
  if [[ "${6:-}" == regular ]]; then
    policy=""
  fi
  printf '2026-12-17 %s Df testmanagerd[95534:13cf9c38] [com.apple.dt.xctest:Default] <XCTestSession: 0xb06cfa3e0> pid %s %s processName: %s pid: %s state: running background%s event: 7\n' \
    "$1" "$2" "$3" "$4" "$5" "$policy"
}

reach_got() {
  printf '2026-12-17 %s Df testmanagerd[95534:13cf9c38] [com.apple.dt.xctest:Default] Got bundle ID %s and path %s for pid %s\n' \
    "$1" "$2" "$3" "$4"
}

# A test of this build's runner that launches this build's uniterm, as pid 2611.
reach_test() {
  local time="$1" runner="$2" test="$3"
  reach_mark "$time" "$runner" "Runner bundle: $reach_runner"
  reach_mark "$time" "$runner" "Test start: -[$test]"
  reach_mark "$time" "$runner" "Launched uniterm"
  reach_session "$time" "$runner" "dev.uniterm.app@$reach_app" uniterm 2611
  reach_endpoint "$time" "$runner" 2611
}

expect_reaches() {
  local name="$1" want="$2" expected="$3" absent="${4:-}" actual=0
  python3 "$root/scripts/ui-run-reaches.py" --products "$reach_products" --log "$reach/log" \
    --json "$reach/json" >"$reach/out" 2>"$reach/err" || actual=$?
  cat "$reach/out" "$reach/err" >"$reach/both"
  if [[ "$actual" != "$want" ]] || ! grep -qF -- "$expected" "$reach/both" ||
    { [[ -n "$absent" ]] && grep -qF -- "$absent" "$reach/both"; }; then
    echo "FAIL: $name: expected exit $want with \"$expected\"${absent:+ and no \"$absent\"}, got exit $actual" >&2
    cat "$reach/both" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_reach_json() {
  local name="$1" filter="$2"
  if ! jq -e "$filter" "$reach/json" >/dev/null; then
    echo "FAIL: $name: the JSON does not satisfy $filter" >&2
    cat "$reach/json" >&2
    exit 1
  fi
  echo "PASS: $name"
}

cc_test="PaneInspectorUITests testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem"
{
  reach_test 20:07:17.530 95231 "$cc_test"
  reach_session 20:07:17.772 95231 "com.google.Chrome@/Applications/Google Chrome.app" "google chrome" 4023
  printf '2026-12-17 20:07:22.142 Df testmanagerd[95534:13cf9c38] [com.apple.dt.xctest:Default] Found interrupting elements (\n'
  printf '    "AX element pid: 1086, token: PgQAAAAAAABvY29jOQMAAAAAAAA="\n)\n'
  reach_got 20:07:22.143 com.apple.controlcenter /System/Library/CoreServices/ControlCenter.app 1086
  reach_session 20:07:22.148 95231 "com.apple.controlcenter@/System/Library/CoreServices/ControlCenter.app" controlcenter 1086
  reach_endpoint 20:07:22.150 95231 1086
  reach_mark 20:07:28.899 95231 "Test end: -[$cc_test]"
} >"$reach/log"
expect_reaches "a reach into Control Center is listed with the test that made it" 0 \
  "com.apple.controlcenter, pid 1086, /System/Library/CoreServices/ControlCenter.app, during PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem, at 2026-12-17 20:07:22.150"
expect_reaches "a process whose state testmanagerd only logged is not a reach" 0 "1 process(es) outside" "google chrome"
expect_reaches "the build's own uniterm is not listed" 0 "1 process(es) outside" "pid 2611"
expect_reach_json "the JSON keeps every reach, with its daemon and session" \
  '(.entries | length == 2)
   and (.entries[] | select(.pid == 2611) | .owned == true)
   and (.entries[] | select(.pid == 1086) | .bundle == "com.apple.controlcenter"
     and .path == "/System/Library/CoreServices/ControlCenter.app"
     and .test == "PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem"
     and .timestamp == "2026-12-17 20:07:22.150" and .daemon_pid == 95534 and .session_pid == 95231
     and .activation_policy == "accessory" and .owned == false)'

reach_test 20:06:28.455 95231 "PaneInspectorUITests testABrowserTabShowsItsAddressAndLoadState" >"$reach/log"
expect_reaches "a run that reached only the build's own processes lists nothing" 0 \
  "opened no session outside the build, in 1 endpoint request(s)"

{
  reach_test 20:07:17.530 95231 "$cc_test"
  reach_got 20:07:21.043 com.google.Chrome "/Applications/Google Chrome.app" 4023
  reach_endpoint 20:07:21.054 95231 4023
} >"$reach/log"
expect_reaches "a path with spaces is read whole" 0 "com.google.Chrome, pid 4023, /Applications/Google Chrome.app, during"

{
  reach_test 20:07:17.530 95231 "$cc_test"
  reach_endpoint 20:07:21.054 95231 4500
} >"$reach/log"
expect_reaches "a reached pid that no line names counts as outside" 0 \
  "no bundle ID in the log, pid 4500, no path in the log"

{
  reach_test 20:06:38.000 95231 "$cc_test"
  reach_got 20:06:38.600 com.apple.WebKit.WebContent "(null)" 95793
  reach_session 20:06:38.665 95231 com.apple.WebKit.WebContent com.apple.webkit.webcontent 95793
  reach_endpoint 20:06:38.700 95231 95793
} >"$reach/log"
expect_reaches "a process logged with no path counts as outside" 0 \
  "com.apple.WebKit.WebContent, pid 95793, no path in the log"

{
  reach_test 20:07:00.000 95231 "$cc_test"
  reach_session 20:07:01.000 95231 "dev.uniterm.app@$reach/Build/Products-other/Debug/uniterm.app" uniterm 3001
  reach_endpoint 20:07:01.001 95231 3001
} >"$reach/log"
expect_reaches "a folder that only shares the products folder's prefix is outside" 0 "pid 3001, $reach/Build/Products-other"

{
  reach_test 20:07:00.000 95231 "$cc_test"
  reach_session 20:07:01.000 95231 "com.github.wez.wezterm@/Users/someone/Applications/WezTerm.app" wezterm-gui 69378 regular
  reach_endpoint 20:07:01.001 95231 69378
} >"$reach/log"
expect_reaches "an app in a home folder's Applications is outside" 0 \
  "com.github.wez.wezterm, pid 69378, /Users/someone/Applications/WezTerm.app"
expect_reach_json "a session line that names no activation policy is a regular app's" \
  '.entries[] | select(.pid == 69378) | .activation_policy == "regular"'

other_runner="$reach/other/Build/Products/Debug/uniterm UITests-Runner.app"
{
  reach_test 20:07:00.000 95231 "$cc_test"
  reach_mark 20:07:00.100 777 "Runner bundle: $other_runner"
  reach_mark 20:07:00.100 777 "Test start: -[MenuBarUITests testTheDropDownRendersLikeASystemMenu]"
  reach_session 20:07:01.000 777 "com.apple.controlcenter@/System/Library/CoreServices/ControlCenter.app" controlcenter 1086
  reach_endpoint 20:07:01.001 777 1086
} >"$reach/log"
expect_reaches "another checkout's runner and its reaches are left out" 0 \
  "Left out a runner from another build: $other_runner" "pid 1086"

{
  reach_test 20:07:00.000 95231 "$cc_test"
  reach_mark 20:07:05.000 95231 "Test end: -[$cc_test]"
  reach_session 20:07:05.100 95231 "com.github.wez.wezterm@/Applications/WezTerm.app" wezterm-gui 69378
  reach_endpoint 20:07:05.101 95231 69378
} >"$reach/log"
expect_reaches "a reach after a test's end names the test before it" 0 \
  "during between tests, after PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem"

{
  reach_mark 20:06:59.000 95231 "Runner bundle: $reach_runner"
  reach_session 20:06:59.100 95231 "com.github.wez.wezterm@/Applications/WezTerm.app" wezterm-gui 69378
  reach_endpoint 20:06:59.101 95231 69378
  reach_test 20:07:00.000 95231 "$cc_test"
} >"$reach/log"
expect_reaches "a reach before any test says so" 0 \
  "com.github.wez.wezterm, pid 69378, /Applications/WezTerm.app, during before the first test"

# Pids wrap within a run, and the compact log is not strictly in time order. The lines are written
# out of order on purpose. pid 2611 is this build's uniterm first, then WezTerm, and each reach takes
# the process the pid named at that moment.
{
  reach_session 20:07:30.000 95231 "com.github.wez.wezterm@/Applications/WezTerm.app" wezterm-gui 2611
  reach_endpoint 20:07:30.001 95231 2611
  reach_test 20:07:17.530 95231 "$cc_test"
  reach_mark 20:07:28.899 95231 "Test end: -[$cc_test]"
  reach_test 20:07:29.000 95231 "PaneInspectorUITests testExpandingACollapsedTerminalTabShowsItsProcess"
} >"$reach/log"
expect_reaches "a reused pid takes the process it named at the reach" 0 \
  "com.github.wez.wezterm, pid 2611, /Applications/WezTerm.app, during PaneInspectorUITests.testExpandingACollapsedTerminalTabShowsItsProcess"
expect_reach_json "a reused pid's earlier reach stays the build's own" \
  '[.entries[] | select(.pid == 2611) | .owned] | sort == [false, true, true]'

{
  reach_test 20:07:00.000 95231 "$cc_test"
  reach_endpoint 20:07:01.001 95231 4600
  reach_session 20:07:01.050 95231 "com.apple.Preview@/System/Applications/Preview.app" preview 4600
} >"$reach/log"
expect_reaches "a reach with no line naming its pid before it counts as outside" 0 \
  "no bundle ID in the log, pid 4600, no path in the log"

# A pid whose uniterm has quit names no process at the next reach. The dead uniterm's path must not
# vouch for it, or a reach into the user's app would pass as the build's own.
reach_ended() {
  printf '2026-12-17 %s Df testmanagerd[95534:13cf9c38] [com.apple.dt.xctest:Default] <XCTestSession: 0xb06cfa3e0> pid 95231 dev.uniterm.app@%s processName: uniterm pid: 2611 state: not running event: 38\n' \
    "$1" "$reach_app"
}
{
  reach_test 20:07:00.000 95231 "$cc_test"
  reach_ended 20:07:05.000
  reach_endpoint 20:07:06.001 95231 2611
} >"$reach/log"
expect_reaches "a reused pid after its uniterm quit counts as outside" 0 \
  "no bundle ID in the log, pid 2611, no path in the log"

# A session that logged no runner bundle mark could be this build's runner with its mark lost, so
# its reaches fail the list instead of passing it empty. The real log of 2026-12-17 has this shape,
# since it predates the mark.
{
  reach_session 20:07:01.000 95231 "com.apple.controlcenter@/System/Library/CoreServices/ControlCenter.app" controlcenter 1086
  reach_endpoint 20:07:01.001 95231 1086
} >"$reach/log"
printf 'stale\n' >"$reach/json"
expect_reaches "endpoint lines from a session with no runner mark fail the list" 1 \
  "endpoint lines name test session pid 95231, which logged no runner bundle mark" "No UI test"
if [[ -e "$reach/json" ]]; then
  echo "FAIL: a failed list left a JSON file" >&2
  exit 1
fi
echo "PASS: a failed list leaves no JSON file"

# The runner's marks can share a millisecond, and the log may order them either way.
{
  reach_mark 20:07:00.000 95231 "Launched uniterm"
  reach_mark 20:07:00.000 95231 "Runner bundle: $reach_runner"
} >"$reach/log"
expect_reaches "a launch logged before the runner's bundle mark still counts" 1 \
  "launched uniterm, but no endpoint line names its session"

{
  reach_mark 20:07:00.000 95231 "Runner bundle: $reach_runner"
  reach_mark 20:07:00.000 95231 "Test start: -[$cc_test]"
  reach_mark 20:07:00.100 95231 "Launched uniterm"
  printf '2026-12-17 20:07:00.200 Df testmanagerd[95534:13cf9c38] [com.apple.dt.xctest:Default] Test session <XCTestSession: 0xb06cfa3e0> pid 95231 asked for an endpoint into pid 2611\n'
} >"$reach/log"
expect_reaches "a launch with no endpoint line fails, since the log may be reworded" 1 \
  "launched uniterm, but no endpoint line names its session" "opened no session"

{
  reach_mark 20:07:00.000 95231 "Runner bundle: $reach_runner"
  reach_mark 20:07:00.000 95231 "Test start: -[$cc_test]"
  reach_mark 20:07:00.500 95231 "Test end: -[$cc_test]"
} >"$reach/log"
expect_reaches "a run whose tests launched nothing passes with no endpoint line" 0 \
  "opened no session outside the build, in 0 endpoint request(s)"

printf '2026-12-17 20:07:00.000 Df testmanagerd[95534:13cf9c38] [com.apple.dt.xctest:Default] Checking accessibility\n' \
  >"$reach/log"
expect_reaches "a window with no runner marks and no endpoint lines lists nothing and passes" 0 \
  "No UI test of this build ran in this window"

{
  reach_test 20:07:17.530 95231 "$cc_test"
  reach_got 20:07:21.043 com.google.Chrome "/Applications/Google Chrome.app" 4023
  reach_endpoint 20:07:21.054 95231 4023
} >"$reach/log"
# The shard's check step owns the annotations, so the list makes none of its own. Each entry would
# otherwise show up twice on the pull request.
GITHUB_ACTIONS=true expect_reaches "under GitHub Actions the list itself makes no annotation" 0 \
  "com.google.Chrome, pid 4023" "::warning"
cp "$reach/json" "$reach/outside.json"

reach_test 20:06:28.455 95231 "PaneInspectorUITests testABrowserTabShowsItsAddressAndLoadState" >"$reach/log"
expect_reaches "the build's own reaches still go to the JSON" 0 "opened no session outside the build"
cp "$reach/json" "$reach/own.json"

expect_reach_check() {
  local name="$1" list="$2" mode="$3" want="$4" expected="$5" absent="${6:-}" actual=0
  GITHUB_ACTIONS=true python3 "$root/scripts/ui-run-reaches.py" --check "$list" --on-outside "$mode" \
    >"$reach/check" 2>&1 || actual=$?
  if [[ "$actual" != "$want" ]] || ! grep -qF -- "$expected" "$reach/check" ||
    { [[ -n "$absent" ]] && grep -qF -- "$absent" "$reach/check"; }; then
    echo "FAIL: $name: expected exit $want with \"$expected\"${absent:+ and no \"$absent\"}, got exit $actual" >&2
    cat "$reach/check" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_reach_check "with the failure on, a reach outside the build fails the shard" "$reach/outside.json" fail 1 \
  "::error title=UI run reached a process outside the build::com.google.Chrome, pid 4023"
expect_reach_check "with the failure off, a reach outside the build warns and passes" "$reach/outside.json" warn 0 \
  "::warning title=UI run reached a process outside the build::com.google.Chrome, pid 4023" "::error"
expect_reach_check "with the failure on, a list of only the build's own passes" "$reach/own.json" fail 0 \
  "opened no session outside the build, in 1 reach(es)" "::"
expect_reach_check "with the failure off, a list of only the build's own passes quietly" "$reach/own.json" warn 0 \
  "opened no session outside the build" "::"

# The check never asks whether a process still runs. This shell's own pid runs, and a finished child's
# pid does not.
sleep 0 &
gone_pid=$!
wait "$gone_pid"
for pid in "$$" "$gone_pid"; do
  printf '{"entries": [{"bundle": "com.example.Other", "path": "/Applications/Other.app", "pid": %s,
    "test": "T.t", "timestamp": "2026-12-17 20:07:21.054", "owned": false}]}\n' "$pid" >"$reach/pid.json"
  expect_reach_check "with the failure on, an outside process with pid $pid fails" "$reach/pid.json" fail 1 \
    "com.example.Other, pid $pid, /Applications/Other.app"
done

# Each file below names its fault: none at all, an owned flag that is not exactly true or false, JSON
# cut off mid-write, an empty file, and JSON with no entries list.
printf '{"entries": [{"bundle": "com.example.Other", "pid": 1, "owned": "true"}]}\n' >"$reach/owned-a-string.json"
printf '{"entries": [' >"$reach/cut-off.json"
: >"$reach/empty.json"
printf '[]\n' >"$reach/no-entries.json"
for list in missing.json owned-a-string.json cut-off.json empty.json no-entries.json; do
  expect_reach_check "with the failure on, the list $list fails" "$reach/$list" fail 1 \
    "::error title=UI run's reaches are unknown::"
  expect_reach_check "with the failure off, the list $list warns and passes" "$reach/$list" warn 0 \
    "::warning title=UI run's reaches are unknown::"
done

# The workflow's own step ships with the failure on, and turning it off is one word on its run line.
check_step="$(awk '
  /- name: Check the processes this shard reached/ { found = 1; next }
  found && /^        run: / { sub(/^        run: /, ""); print; exit }
' "$root/.github/workflows/ci.yml")"
if [[ "$check_step" != *"--on-outside fail"* ]]; then
  echo "FAIL: the shard's reach check in ci.yml does not ship with --on-outside fail: \"$check_step\"" >&2
  exit 1
fi
echo "PASS: the shard's reach check in ci.yml ships with the failure on"

expect_check_step() {
  local name="$1" step="$2" list="$3" want="$4" expected="$5" actual=0
  local dir="$scratch/check-step-$RANDOM"
  mkdir -p "$dir/scripts" "$dir/.build/DerivedData-test"
  cp "$root/scripts/ui-run-reaches.py" "$dir/scripts/"
  if [[ -n "$list" ]]; then
    cp "$list" "$dir/.build/DerivedData-test/ui-run-reaches.json"
  fi
  printf '%s\n' "$step" >"$dir/step.sh"
  (cd "$dir" && env -u GITHUB_ACTIONS bash step.sh >"$dir/out" 2>&1) || actual=$?
  if [[ "$actual" != "$want" ]] || ! grep -qF -- "$expected" "$dir/out"; then
    echo "FAIL: $name: expected exit $want with \"$expected\", got exit $actual" >&2
    cat "$dir/out" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_check_step "the shipped step fails the shard on a reach outside the build" \
  "$check_step" "$reach/outside.json" 1 "com.google.Chrome, pid 4023"
expect_check_step "the shipped step passes on a list of only the build's own" \
  "$check_step" "$reach/own.json" 0 "opened no session outside the build"
expect_check_step "the shipped step fails on a missing list" \
  "$check_step" "" 1 "the shard's list of reached processes is unknown"
expect_check_step "turning the failure off is one word, and the same list then passes" \
  "${check_step/--on-outside fail/--on-outside warn}" "$reach/outside.json" 0 "com.google.Chrome, pid 4023"

# A shard whose tests pass and whose check fails has not kept a log, and the gesture records in it
# name the cause of a reach. The collection step must run for that failure too, and the upload must
# carry the list.
step_field() {
  awk -v name="$1" -v field="$2" '
    $0 ~ "- name: " name { found = 1; next }
    found && /^      - / { exit }
    found && $0 ~ "^        " field ":" { sub("^        " field ": ", ""); print; exit }
  ' "$root/.github/workflows/ci.yml"
}

if ! grep -qF -- "id: reaches" <(awk '/- name: Check the processes this shard reached/ { found = 1; next } found && /^      - / { exit } found' "$root/.github/workflows/ci.yml"); then
  echo "FAIL: the shard's reach check in ci.yml has no id for later steps to read" >&2
  exit 1
fi
echo "PASS: the shard's reach check has an id"

collect_if="$(step_field "Collect the kept log if the shard did not keep one" if)"
if [[ "$collect_if" != *"steps.reaches.outcome == 'failure'"* || "$collect_if" != "always()"* ]]; then
  echo "FAIL: the collection step does not run when the reach check fails: \"$collect_if\"" >&2
  exit 1
fi
echo "PASS: the collection step runs when the reach check fails"

if ! awk '/- name: Keep the UI test results/ { found = 1; next } found && /^      - / { exit } found' \
  "$root/.github/workflows/ci.yml" | grep -qF ".build/DerivedData-test/ui-run-reaches.json"; then
  echo "FAIL: the step that keeps the UI test results does not upload ui-run-reaches.json" >&2
  exit 1
fi
echo "PASS: the step that keeps the UI test results uploads the list"

# The crash report summary decides which crashes are the build's own by the same rule. A report
# redacts a path under a home folder to /Users/USER/*/<executable>, but keeps the main image's UUID.
# So a redacted process is matched by the LC_UUID of an executable in the products. The fixtures
# build two tiny Mach-O executables, one thin and one universal. Each row's shape was seen in a real
# report.
crash="$scratch/crash"
crash_products="$crash/Build/Products"
mkdir -p "$crash/reports"

if ! python3 -B - "$root/scripts/report-crash-reports.py" "$crash_products" "$crash/reports" <<'PY'; then
import importlib.util
import json
import os
import struct
import sys
import uuid
from pathlib import Path

spec = importlib.util.spec_from_file_location("report_crash_reports", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

products_dir = sys.argv[2]
reports = Path(sys.argv[3])

RUNNER_UUID = "16a22cd3-4130-3d38-9612-5ce6b549542b"
OTHER_UUID = "0f0e0d0c-0b0a-0908-0706-050403020100"
HELPER_UUIDS = ["11111111-2222-3333-4444-555555555555", "66666666-7777-8888-9999-aaaaaaaaaaaa"]


def thin(image_uuid):
    """A 64-bit Mach-O header with one load command, LC_UUID."""
    header = struct.pack("<IiiIIIII", 0xFEEDFACF, 0x0100000C, 0, 2, 1, 24, 0, 0)
    return header + struct.pack("<II", 0x1B, 24) + uuid.UUID(image_uuid).bytes


def executable(relative, data):
    path = Path(products_dir) / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    os.chmod(path, 0o755)


executable("Debug/uniterm UITests-Runner.app/Contents/MacOS/uniterm UITests-Runner", thin(RUNNER_UUID))

slices = [thin(u) for u in HELPER_UUIDS]
fat = struct.pack(">II", 0xCAFEBABE, len(slices))
offset = 4096
for data in slices:
    fat += struct.pack(">iiIII", 0x0100000C, 0, offset, len(data), 12)
    offset += 4096
body = bytearray(fat.ljust(4096, b"\0"))
for data in slices:
    body += data.ljust(4096, b"\0")
executable("Debug/uniterm.app/Contents/Helpers/ImageDecoder", bytes(body))

products = module.Products([products_dir])

rows = [
    ("a redacted app in a home folder is outside", "/Users/USER/*/wezterm-gui", "launchd", True),
    (
        "an app in a home folder's Applications is outside",
        "/Users/someone/Applications/WezTerm.app/Contents/MacOS/wezterm-gui",
        "launchd",
        True,
    ),
    (
        "a system app is outside",
        "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter",
        "launchd",
        True,
    ),
    ("a redacted runner whose UUID the products hold is the build's own", "/Users/USER/*/uniterm UITests-Runner", "launchd", False, RUNNER_UUID),
    ("a redacted process that only shares the runner's name is outside", "/Users/USER/*/uniterm UITests-Runner", "launchd", True, OTHER_UUID),
    ("a redacted helper matching a universal file's second slice is the build's own", "/Users/USER/*/ImageDecoder", "launchd", False, HELPER_UUIDS[1].upper()),
    (
        "a process under the products is the build's own",
        products_dir + "/Debug/uniterm.app/Contents/MacOS/uniterm",
        "launchd",
        False,
    ),
    (
        "a folder that shares the products folder's prefix is outside",
        products_dir + "-other/Debug/uniterm.app/Contents/MacOS/uniterm",
        "launchd",
        True,
    ),
    ("a helper xctest started is the build's own", "/Users/USER/*/ImageDecoderHelper", "xctest", False),
    ("a redacted xctest copy with no known parent is outside", "/private/var/folders/*/xctest", "Exited process", True),
]

failed = False
for index, (name, proc_path, parent, outside, *image) in enumerate(rows):
    report = reports / f"case-{index}.ips"
    header = {"bug_type": "309", "app_name": "case"}
    used = [{"uuid": image[0] if image else OTHER_UUID, "path": proc_path}]
    body = {
        "procPath": proc_path,
        "parentProc": parent,
        "exception": {"type": "EXC_BAD_ACCESS"},
        "threads": [],
        "usedImages": used,
    }
    report.write_text(json.dumps(header) + "\n" + json.dumps(body))

    _, _, actual = module.summarize(report, products)
    if actual != outside:
        print(f"FAIL: {name}: expected outside={outside}, got {actual}", file=sys.stderr)
        failed = True
    else:
        print(f"PASS: {name}")

sys.exit(1 if failed else 0)
PY
  exit 1
fi

# A run in which uniterm itself crashed fails, whatever its tests said. A crash of a helper or of the
# test runner is listed and never fails the run, since some tests crash the helpers on purpose.
app_crash="$scratch/app-crash"
mkdir -p "$app_crash/none" "$app_crash/helper" "$app_crash/app" "$app_crash/out"
: >"$app_crash/marker"
sleep 1

write_crash_report() {
  python3 -I - "$1" "$2" <<'PY'
import json
import sys

folder, name = sys.argv[1:3]
header = {"bug_type": "309", "app_name": name}
body = {"procName": name, "procPath": "/Users/USER/*/" + name, "parentProc": "launchd", "exception": {"type": "EXC_BAD_ACCESS"}, "threads": [], "usedImages": []}
with open(f"{folder}/{name}-2026-12-20-100000.ips", "w") as handle:
    handle.write(json.dumps(header) + "\n" + json.dumps(body))
PY
}

write_crash_report "$app_crash/helper" ImageDecoder
mkdir -p "$app_crash/garbled-app" "$app_crash/garbled-helper" "$app_crash/old-format"
printf 'not json\n{' >"$app_crash/garbled-app/uniterm-2026-12-20-100000.ips"
printf 'not json\n{' >"$app_crash/garbled-helper/ImageDecoder-2026-12-20-100000.ips"
printf 'Process: uniterm\n' >"$app_crash/old-format/uniterm-2026-12-20-100000.crash"
write_crash_report "$app_crash/app" uniterm
write_crash_report "$app_crash/app" ImageDecoder

crash_status() {
  local folder="$1"
  shift
  local status=0
  python3 -I "$root/scripts/report-crash-reports.py" "$app_crash/marker" "$app_crash/out" \
    --products "$app_crash/no-products" --reports-dir "$app_crash/$folder" "$@" >/dev/null 2>&1 || status=$?
  echo "$status"
}

expect_crash_status() {
  local name="$1" want="$2" got="$3"
  if [[ "$got" != "$want" ]]; then
    echo "FAIL: $name: expected exit $want, got $got" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_crash_status "a run with no crash report passes" 0 "$(crash_status none --fail-on-app-crash)"
expect_crash_status "a crash of a helper does not fail the run" 0 "$(crash_status helper --fail-on-app-crash)"
expect_crash_status "a crash of uniterm fails the run" 3 "$(crash_status app --fail-on-app-crash)"
expect_crash_status "a crash of uniterm is only listed without the flag" 0 "$(crash_status app)"
expect_crash_status "an unreadable report named for uniterm fails the run" 3 "$(crash_status garbled-app --fail-on-app-crash)"
expect_crash_status "an unreadable report named for a helper does not fail the run" 0 "$(crash_status garbled-helper --fail-on-app-crash)"
expect_crash_status "a .crash report named for uniterm fails the run" 3 "$(crash_status old-format --fail-on-app-crash)"

vm_run="$(awk '/report-crash-reports.py/ { found = 1 } found { print } /--fail-on-app-crash/ && found { exit }' "$root/scripts/run-ui-tests-in-vm.sh")"
if [[ "$vm_run" != *"--fail-on-app-crash"* ]]; then
  echo "FAIL: the VM run does not fail when uniterm crashed" >&2
  exit 1
fi
echo "PASS: the VM run fails when uniterm crashed"
vm_script="$(cat "$root/scripts/run-ui-tests-in-vm.sh")"
if [[ "$vm_script" != *'"$app_crash" -eq 3'* || "$vm_script" != *"could not read the crash reports"* ]]; then
  echo "FAIL: the VM run does not tell an unreadable crash report apart from a crash of uniterm" >&2
  exit 1
fi
echo "PASS: the VM run names an unreadable crash report apart from a crash of uniterm"
ci_run="$(awk '/report-crash-reports.py/ { found = 1 } found { print } /--products/ && found { exit }' "$root/.github/workflows/ci.yml")"
if [[ "$ci_run" != *"--fail-on-app-crash"* ]]; then
  echo "FAIL: the CI shard does not fail when uniterm crashed" >&2
  exit 1
fi
echo "PASS: the CI shard fails when uniterm crashed"

# The swift test watchdog samples with macOS's `sample`, so it is proved only on macOS. CI's checks job
# runs the cases above on Linux, and a macOS job runs all of them when the inputs of this script change.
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

# bash 3.2 runs the script's EXIT trap in a background job that is signaled before it has finished
# starting. The watcher is signaled that early when the command ends at once. This copy signals the
# watcher as it forks, which lands in that window on most runs.
early="$scratch/run-swift-tests-early.sh"
sed -e 's/^watch_tests &$/exec 3>\&2 2>\/dev\/null; watch_tests \&/' \
  -e 's/^watcher=\$!$/watcher=$!; kill "$watcher"; wait "$watcher" || true; exec 2>\&3 3>\&-/' \
  "$root/scripts/run-swift-tests.sh" >"$early"
if ! grep -q '^watcher=\$!; kill "\$watcher"' "$early"; then
  echo "FAIL: the early-signal check found no watcher launch to patch in run-swift-tests.sh" >&2
  exit 1
fi

mkdir -p "$scratch/early-tmp"
early_failures=0
for run in 1 2 3 4 5 6 7 8; do
  early_status=0
  TMPDIR="$scratch/early-tmp" RUN_SWIFT_TESTS_POLL=1 RUN_SWIFT_TESTS_GRACE=5 RUN_SWIFT_TESTS_KEEP="" \
    /bin/bash "$early" 30 "$watch_dir/passing" >"$scratch/early-out" 2>"$scratch/early-err" ||
    early_status=$?

  if ((early_status != 0)) || [[ -s "$scratch/early-err" ]] ||
    ! grep -qF "after the tests" "$scratch/early-out"; then
    early_failures=$((early_failures + 1))
    cp "$scratch/early-err" "$scratch/early-err-kept"
  fi
done
if ((early_failures > 0)); then
  echo "FAIL: $early_failures of 8 runs whose watcher was signaled as it started lost their scratch folder" >&2
  cat "$scratch/early-err-kept" >&2
  exit 1
fi
if [[ -n "$(ls -A "$scratch/early-tmp")" ]]; then
  echo "FAIL: runs whose watcher was signaled as it started left their scratch folder behind" >&2
  ls -A "$scratch/early-tmp" >&2
  exit 1
fi
echo "PASS: a watcher signaled as it starts leaves the scratch folder to the script"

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

test_build_paths="$(derived_data_paths test-app-here)"
for target in build test-helper-sandbox; do
  if [[ -z "$test_build_paths" ]] || [[ "$(derived_data_paths "$target")" == "$test_build_paths" ]]; then
    echo "FAIL: make test-app builds into the same folder as make $target: $test_build_paths" >&2
    exit 1
  fi
done
echo "PASS: the UI tests build apart from the app the helper sandbox probes"

# test-app-shard uses TEST_DERIVED_DATA like test-app.
shard_build_paths="$(derived_data_paths "test-app-shard-here SHARD=0 SHARDS=1")"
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

# Xcode can reuse the GhosttyKit module it compiled from another `ghostty.h`, so every recipe that
# builds with Xcode deletes those modules first, in the folder it builds into. This proves the files
# are gone when the build starts. It does not reproduce Xcode's failure.
#
# The recipes run from a copy of the Makefile and scripts, against scratch folders. Stand-ins for
# xcodebuild, xcrun, and the UI runner record what they find, so this takes no screen and no lock. The
# UI runner's stand-in must still find the module, since a UI recipe deletes under the runner's lock.
modules="$scratch/modules"
module_dir="Build/Intermediates.noindex/SwiftExplicitPrecompiledModules"
mkdir -p "$modules/bin" "$modules/home" "$modules/app/scripts"
cp "$root/Makefile" "$modules/app/"
cp -R "$root/scripts/." "$modules/app/scripts/"
cat >"$modules/bin/xcodebuild" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
derived="" bundle="" enumeration="" action=""
while (($#)); do
  case "$1" in
    -derivedDataPath) derived="$2" ;;
    -resultBundlePath) bundle="$2" ;;
    -test-enumeration-output-path) enumeration="$2" ;;
    build | build-for-testing | test | test-without-building) action="$1" ;;
  esac
  shift
done

# Listing the tests builds nothing.
if [[ "$action" == test-without-building ]]; then
  printf '{"values":[{"children":[{"name":"uniterm UITests","children":[{"name":"TabsUITests","children":[{}]}]}]}]}' \
    >"$enumeration"
  exit 0
fi

ghostty=gone other=gone
[[ ! -e "$derived/$MODULE_DIR/GhosttyKit-x.pcm" ]] || ghostty=present
[[ ! -e "$derived/$MODULE_DIR/Other-x.pcm" ]] || other=present
echo "$action ghostty=$ghostty other=$other" >>"$MODULE_LOG"

# A build leaves a module of its own, which the next build must delete again.
mkdir -p "$derived/$MODULE_DIR"
: >"$derived/$MODULE_DIR/GhosttyKit-x.pcm"
[[ -z "$bundle" ]] || mkdir -p "$bundle"
EOF
cat >"$modules/app/scripts/run-ui-tests.sh" <<'EOF'
#!/usr/bin/env bash
# A build takes no lock.
if [[ "${1:-}" == --build-only ]]; then
  shift
  exec "$@"
fi

ghostty=gone
[[ ! -e "$UI_DERIVED/$MODULE_DIR/GhosttyKit-x.pcm" ]] || ghostty=present
echo "lock ghostty=$ghostty" >>"$MODULE_LOG"
exec "$@"
EOF
printf '#!/bin/sh\necho "{\\"totalTestCount\\": 1}"\n' >"$modules/bin/xcrun"
chmod +x "$modules/bin/xcodebuild" "$modules/bin/xcrun" "$modules/app/scripts/run-ui-tests.sh"

plant_modules() {
  local folder
  for folder in "$modules/app/DerivedData" "$modules/app/DerivedData-test"; do
    mkdir -p "$folder/$module_dir"
    : >"$folder/$module_dir/GhosttyKit-x.pcm"
    : >"$folder/$module_dir/Other-x.pcm"
  done
}

# Arguments: a name, what the stand-ins must record, and the make target with its arguments.
expect_modules() {
  local name="$1" expected="$2" status=0
  shift 2
  : >"$modules/log"
  HOME="$modules/home" PATH="$modules/bin:$PATH" MODULE_DIR="$module_dir" MODULE_LOG="$modules/log" \
    UI_DERIVED="$modules/app/DerivedData-test" \
    make -C "$modules/app" -o ghostty -o check-ghosttykit-imports -o check-private-webkit \
    -o check-janet-isolation -o check-resolved-directory \
    DERIVED_DATA="$modules/app/DerivedData" TEST_DERIVED_DATA="$modules/app/DerivedData-test" \
    "$@" >"$scratch/log" 2>&1 || status=$?
  if [[ $status -ne 0 ]] || [[ "$(cat "$modules/log")" != "$expected" ]]; then
    echo "FAIL: stale GhosttyKit modules: $name: exit $status, expected:" >&2
    echo "$expected" >&2
    echo "got:" >&2
    cat "$modules/log" "$scratch/log" >&2
    exit 1
  fi
}

expect_modules "make build with no build folder yet" "build ghostty=gone other=gone" build

plant_modules
expect_modules "make build" "build ghostty=gone other=present" build

plant_modules
expect_modules "make test-app-here" \
  $'lock ghostty=present\ntest ghostty=gone other=present' test-app-here

plant_modules
expect_modules "make test-app-select-here" \
  $'lock ghostty=present\ntest ghostty=gone other=present' test-app-select-here UI_TESTS=TabsUITests

plant_modules
expect_modules "make test-app-shard-here" \
  $'build-for-testing ghostty=gone other=present\nlock ghostty=present\nlock ghostty=present\ntest ghostty=gone other=present' \
  test-app-shard-here SHARD=0 SHARDS=1
echo "PASS: every Xcode build starts without the compiled GhosttyKit modules"

# The stop has no override. A UI run through make clears the record's folder variable in the
# recipe's own text, so a value set in the environment or on the command line never reaches the
# runner. Only these fixtures, which call the runner directly, use a scratch record.
for target in test-app-here "test-app-select-here UI_TESTS=TabsUITests" "test-app-shard-here SHARD=0 SHARDS=1"; do
  # shellcheck disable=SC2086 # the target string carries its own arguments
  recipe="$(UNITERM_UI_RECORD_DIR=/bypass make -C "$root" -n $target UNITERM_UI_RECORD_DIR=/bypass)"
  runner_lines="$(printf '%s\n' "$recipe" |
    awk '{ if (sub(/\\$/, "")) { joined = joined $0; next } print joined $0; joined = "" }' |
    grep -E 'scripts/run-ui-test(s|-selection)\.sh' || true)"
  if [[ -z "$runner_lines" ]]; then
    echo "FAIL: make $target runs no UI runner" >&2
    exit 1
  fi
  while IFS= read -r line; do
    if ! grep -qE 'UNITERM_UI_RECORD_DIR= [^;]*scripts/run-ui-test(s|-selection)\.sh' <<<"$line" ||
      grep -qF /bypass <<<"$line"; then
      echo "FAIL: make $target can move a UI run off the user's record: $line" >&2
      exit 1
    fi
  done <<<"$runner_lines"
done
echo "PASS: no variable moves a make UI run off the user's record"

# A CI step's timeout ends only the step's shell, so a build the recipe started directly would run on
# under the steps that follow. The shard's build goes through the runner, which ends it at the run's
# deadline.
recipe="$(make -C "$root" -n test-app-shard-here SHARD=0 SHARDS=1)"
build_lines="$(grep -F build-for-testing <<<"$recipe" || true)"
if [[ -z "$build_lines" ]] || grep -qvE 'scripts/run-ui-tests\.sh --build-only ' <<<"$build_lines"; then
  echo "FAIL: make test-app-shard-here builds outside the runner, so nothing ends the build at the deadline:" >&2
  echo "$build_lines" >&2
  exit 1
fi
echo "PASS: the shard's build runs under the runner's deadline"

# `swift test --filter` takes a regular expression, so a name may hold `|`, `$`, or a quote. Each name
# must reach swift as typed, as one argument. A fake swift records what it got, one argument a line.
fake_swift="$scratch/fake-swift"
mkdir -p "$fake_swift"
cat >"$fake_swift/swift" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$FAKE_SWIFT_ARGS"
EOF
chmod +x "$fake_swift/swift"

expect_filters() {
  local name="$1" tests="$2" expected="$3" status=0
  : >"$scratch/swift-args"
  PATH="$fake_swift:$PATH" FAKE_SWIFT_ARGS="$scratch/swift-args" \
    make -C "$root" -o ghostty test-package-select PACKAGE_TESTS="$tests" >"$scratch/log" 2>&1 || status=$?
  if [[ $status -ne 0 ]] || [[ "$(grep -A1 -x -- --filter "$scratch/swift-args" | grep -vx -- --filter)" != "$expected" ]]; then
    echo "FAIL: test-package-select: $name: exit $status, swift got:" >&2
    cat "$scratch/swift-args" "$scratch/log" >&2
    exit 1
  fi
}

expect_filters "a pipe" 'OpenWithTests|RoutedOpenerTests' 'OpenWithTests|RoutedOpenerTests'
expect_filters "a dollar" 'Foo$ ^Foo\.bar$' $'Foo$\n^Foo\\.bar$'
expect_filters "a quote and a backtick" "it's \`echo\`" $'it\'s\n`echo`'
echo "PASS: test-package-select passes each name to swift as typed"

# A selected run runs the log store classes of its own targets in a process of their own, and no other.
planned_swift="$scratch/planned-swift"
mkdir -p "$planned_swift"
cat >"$planned_swift/swift" <<'FAKE'
#!/usr/bin/env bash
printf '%s ' "$@" >>"$FAKE_SWIFT_ARGS"
printf '\n' >>"$FAKE_SWIFT_ARGS"
FAKE
chmod +x "$planned_swift/swift"

run_planned() {
  : >"$scratch/swift-args"
  PATH="$planned_swift:$PATH" FAKE_SWIFT_ARGS="$scratch/swift-args" \
    make -C "$root" -o ghostty test-package-planned PACKAGE_TARGETS="$1" >"$scratch/log" 2>&1
}

planned_fail() {
  echo "FAIL: test-package-planned: $1" >&2
  cat "$scratch/swift-args" "$scratch/log" >&2
  exit 1
}

run_planned "BrowserModelTests ThemeTests" || planned_fail "a run that reaches a log store class failed"
[[ "$(wc -l <"$scratch/swift-args" | tr -d ' ')" == 2 ]] || planned_fail "expected two swift test runs"
sed -n 1p "$scratch/swift-args" | grep -qF -- '--filter ^(BrowserModelTests|ThemeTests)\. --skip LogStoreTests ' ||
  planned_fail "the main run does not leave the log store classes out"
sed -n 2p "$scratch/swift-args" | grep -qF -- '--filter ^(BrowserModelTests)\..*LogStoreTests ' ||
  planned_fail "the second run does not take the reached log store classes alone"
echo "PASS: a selected run takes the log store classes it reaches in a process of their own"

run_planned "ThemeTests" || planned_fail "a run that reaches no log store class failed"
[[ "$(wc -l <"$scratch/swift-args" | tr -d ' ')" == 1 ]] || planned_fail "expected one swift test run"
grep -q "^No log store tests" "$scratch/log" || planned_fail "it does not say that none was reached"
echo "PASS: a selected run that reaches no log store class passes with one run"

# The jobs of a split each take their own targets' log store classes in a process of their own.
: >"$scratch/split-args"
while IFS= read -r targets; do
  run_planned "$targets" || planned_fail "a job of a split failed"
  [[ "$(wc -l <"$scratch/swift-args" | tr -d ' ')" == 2 ]] || planned_fail "a job of a split did not run swift test twice"
  sed -n 1p "$scratch/swift-args" | grep -qF -- ' --skip LogStoreTests ' ||
    planned_fail "a job of a split does not leave the log store classes out of its main run"
  cat "$scratch/swift-args" >>"$scratch/split-args"
done <<<"$split_targets"
if ! python3 - "$root/Packages/UnitermKit/Tests" "$scratch/split-args" >"$scratch/log" 2>&1 <<'PY'; then
import pathlib, re, sys
tests, args = pathlib.Path(sys.argv[1]), open(sys.argv[2]).read()
filters = [found for found in re.findall(r"--filter (\S+)", args) if found.endswith("LogStoreTests")]
classes = [f"{path.relative_to(tests).parts[0]}.{path.stem}" for path in tests.rglob("*LogStoreTests.swift")]
runs = {name: sum(bool(re.search(found, name)) for found in filters) for name in classes}
assert len(filters) == 2 and classes and set(runs.values()) == {1}, (filters, runs)
PY
  echo "FAIL: the jobs of a split do not run each log store class exactly once" >&2
  cat "$scratch/split-args" "$scratch/log" >&2
  exit 1
fi
echo "PASS: the jobs of a split run each log store class exactly once, apart from their main runs"

run_planned "BrowserInspectorTests" || planned_fail "an inspector run failed"
sed -n 1p "$scratch/swift-args" | grep -qF -- '--skip BrowserInspectorSmokeTests' ||
  planned_fail "the inspector run takes the smoke tests"
echo "PASS: a selected run of the inspector's tests skips the smoke tests"

# SwiftPM's own view of the manifest, which needs no build. The manifest only checks that the framework
# folder exists, so an empty one stands in for it.
dump="$scratch/dump"
mkdir -p "$dump/Frameworks/GhosttyKit.xcframework"
cp "$root/Packages/UnitermKit/Package.swift" "$dump/"
if ! swift package --disable-sandbox --package-path "$dump" --scratch-path "$dump/.build" dump-package \
  >"$scratch/dump.json" 2>"$scratch/log"; then
  echo "FAIL: swift could not dump the package manifest" >&2
  cat "$scratch/log" >&2
  exit 1
fi
if ! python3 "$root/scripts/ci-select.py" graph --check "$scratch/dump.json" >"$scratch/log" 2>&1; then
  echo "FAIL: the selection reads the target graph differently from SwiftPM" >&2
  cat "$scratch/log" >&2
  exit 1
fi
echo "PASS: the selection's target graph is SwiftPM's"

for target in test-app-select test-app-select-here; do
  ui_selection="$(make -C "$root" -n -o ghostty "$target" UI_TESTS="A|B it's \"q\" \$x \`echo\`")"
  if [[ "$ui_selection" != *"'A|B it'\\''s \"q\" \$x \`echo\`'"* ]]; then
    echo "FAIL: $target does not quote its names as typed:" >&2
    echo "$ui_selection" >&2
    exit 1
  fi
done
echo "PASS: test-app-select passes its names as typed"

# Where a UI run goes. Stand-ins record the handover, so these start no VM and no test. A wrong answer
# here would take over a user's screen, or leave CI waiting on a question.
handover="$scratch/handover"
mkdir -p "$handover/scripts" "$handover/bin"
cp "$root/scripts/ui-test-runner.sh" "$handover/scripts/"
for name in scripts/run-ui-tests-in-vm.sh scripts/ui-test-setup.sh bin/make bin/sysctl; do
  printf '#!/usr/bin/env bash\n' >"$handover/$name"
  chmod +x "$handover/$name"
done
echo 'printf "vm:%s\n" "$@"' >>"$handover/scripts/run-ui-tests-in-vm.sh"
echo 'echo "setup ran"' >>"$handover/scripts/ui-test-setup.sh"
echo 'shift 2; printf "host:%s\n" "$@"' >>"$handover/bin/make"
echo 'echo "${FAKE_IN_VM:-0}"' >>"$handover/bin/sysctl"

expect_handover() {
  local name="$1" saved="$2" expected_status="$3" expected="$4" status=0
  shift 4
  rm -f "$handover/choice"
  if [[ -n "$saved" ]]; then
    printf '%s\n' "$saved" >"$handover/choice"
  fi

  env -u CI -u UI_TEST_RUNNER PATH="$handover/bin:$PATH" UNITERM_UI_RUNNER_FILE="$handover/choice" "$@" \
    bash "$handover/scripts/ui-test-runner.sh" test-app-select "UI_TESTS=A|B it's" >"$handover/out" 2>&1 </dev/null ||
    status=$?
  if [[ "$status" != "$expected_status" ]] || ! grep -qF -- "$expected" "$handover/out"; then
    echo "FAIL: UI test handover: $name: expected exit $expected_status and '$expected', got exit $status and:" >&2
    cat "$handover/out" >&2
    exit 1
  fi
}

expect_handover "a saved vm runs in the VM" vm 0 "vm:test-app-select-here"
expect_handover "the names reach the VM as typed" vm 0 "vm:UI_TESTS=A|B it's"
expect_handover "a saved host runs here" host 0 "host:test-app-select-here"
expect_handover "the override beats a saved host" host 0 "vm:test-app-select-here" UI_TEST_RUNNER=vm
expect_handover "the override beats a saved vm" vm 0 "host:test-app-select-here" UI_TEST_RUNNER=host
expect_handover "no choice and no terminal stops" "" 2 "Ask the user to choose"
expect_handover "CI never asks" "" 0 "host:test-app-select-here" CI=true
expect_handover "a VM guest never asks" "" 0 "host:test-app-select-here" FAKE_IN_VM=1
expect_handover "an unknown choice stops" laptop 2 "must be vm or host"
echo "PASS: a UI run goes where the machine's choice says, and stops when there is none"

# Which VM a UI run takes. A stand-in for tart keeps each VM's state in files, so no VM starts. A run
# that picks a busy VM would fail to start, and one that ignores a free VM would wait for nothing.
pool="$scratch/vm-pool"
mkdir -p "$pool/bin" "$pool/state" "$pool/locks" "$pool/checkout/scripts"
cp "$root/scripts/run-ui-tests-in-vm.sh" "$root/scripts/ui-test-vm-pool.sh" "$root/scripts/ui-test-vm-guest.sh" \
  "$root/scripts/ui-test-setup.sh" "$root/ghostty.pin" "$pool/checkout/scripts/"
mv "$pool/checkout/scripts/ghostty.pin" "$pool/checkout/"
printf '.build/\n' >"$pool/checkout/.gitignore"
git init --quiet "$pool/checkout"

cat >"$pool/bin/tart" <<'FAKE'
#!/usr/bin/env bash
state="$FAKE_TART_STATE"
command="$1"
shift
case "$command" in
  get) [[ -e "$state/$1.vm" ]] ;;
  set) echo "$*" >>"$state/set" ;;
  list)
    echo "Source Name Disk Size Accessed State"
    for file in "$state"/*.vm; do
      name="$(basename "$file" .vm)"
      power=stopped
      if [[ -e "$state/$name.on" ]]; then power=running; fi
      echo "local  $name  120 GB 62 GB 5 minutes ago $power"
    done
    ;;
  run)
    vm="$1"
    for arg in "$@"; do
      case "$arg" in --dir=out:*) echo "${arg#--dir=out:}" >"$state/$vm.out" ;; esac
    done
    touch "$state/$vm.on"
    while [[ -e "$state/$vm.on" ]]; do sleep 0.05; done
    ;;
  exec)
    vm="$1"
    shift
    case "$1" in
      test) [[ -e "$state/$vm.on" ]] ;;
      sudo) rm -f "$state/$vm.on" ;;
      /bin/bash)
        echo "$vm" >>"$state/runs"
        while [[ -e "$state/$vm.hold" ]]; do sleep 0.05; done
        out="$(cat "$state/$vm.out")"
        mkdir -p "$out/derived-data"
        echo "$vm" >"$out/derived-data/ui-test-kept-log.txt.gz"
        touch "$out/finished"
        ;;
    esac
    ;;
esac
FAKE
chmod +x "$pool/bin/tart"
touch "$pool/state/uniterm-ui.vm" "$pool/state/uniterm-ui2.vm"
printf 'uniterm-ui\nuniterm-ui2\n' >"$pool/list"

pool_env=(env -u UNITERM_UI_VM -u UNITERM_UI_VM_LOCK_HELD -u TART_HOME PATH="$pool/bin:$PATH" HOME="$pool/home"
  FAKE_TART_STATE="$pool/state" UNITERM_UI_VM_LIST="$pool/list" UNITERM_UI_VM_LOCK_DIR="$pool/locks"
  UNITERM_UI_VM_POLL=0.1 UNITERM_UI_RUNNER_FILE="$pool/choice")

pool_run() {
  "${pool_env[@]}" "$@" /bin/bash "$pool/checkout/scripts/run-ui-tests-in-vm.sh" test-app-here
}

pool_fail() {
  echo "FAIL: $1:" >&2
  cat "$pool"/out* "$pool/state/runs" >&2 2>/dev/null || true
  rm -f "$pool/state"/*.hold "$pool/state"/*.on
  exit 1
}

# Waits up to 20 seconds for a command to succeed.
pool_wait() {
  local name="$1" tries=0
  shift
  until "$@"; do
    tries=$((tries + 1))
    [[ "$tries" -lt 200 ]] || pool_fail "$name"
    sleep 0.1
  done
}

pool_runs_are() {
  [[ "$(cat "$pool/state/runs" 2>/dev/null)" == "$1" ]]
}

touch "$pool/state/uniterm-ui.hold" "$pool/state/uniterm-ui2.hold"
pool_run >"$pool/out1" 2>&1 &
pool_first=$!
pool_wait "the first run takes the first VM" pool_runs_are uniterm-ui
pool_run >"$pool/out2" 2>&1 &
pool_second=$!
pool_wait "a second run takes the free VM" pool_runs_are $'uniterm-ui\nuniterm-ui2'
pool_run >"$pool/out3" 2>&1 &
pool_third=$!
pool_wait "a third run says it waits" grep -qF "Waiting for one to finish" "$pool/out3"
pool_runs_are $'uniterm-ui\nuniterm-ui2' || pool_fail "a third run started while both VMs were busy"
rm "$pool/state/uniterm-ui2.hold"
wait "$pool_second" || pool_fail "the second run failed"
pool_wait "the waiting run takes the VM that frees up" pool_runs_are $'uniterm-ui\nuniterm-ui2\nuniterm-ui2'
rm "$pool/state/uniterm-ui.hold"
wait "$pool_first" || pool_fail "the first run failed"
wait "$pool_third" || pool_fail "the third run failed"
echo "PASS: UI runs share the listed VMs, and wait only when all are busy"

for name in uniterm-ui uniterm-ui2; do
  [[ "$(cat "$pool/checkout/.build/ui-test-vm/$name/derived-data/ui-test-kept-log.txt.gz")" == "$name" ]] ||
    pool_fail "overlapping runs of one checkout did not keep separate results"
done
echo "PASS: overlapping UI runs of one checkout keep separate results"

expect_pool_vm() {
  local name="$1" expected="$2"
  shift 2
  rm -f "$pool/state/runs"
  pool_run "$@" >"$pool/out" 2>&1 || pool_fail "$name"
  pool_runs_are "$expected" || pool_fail "$name"
}

echo uniterm-ui2 >"$pool/checkout/.build/ui-test-vm-last"
expect_pool_vm "a run takes the first free VM, not the one an older script used last" uniterm-ui
touch "$pool/state/uniterm-ui.on"
expect_pool_vm "a VM running outside a test run is passed over" uniterm-ui2
expect_pool_vm "a run that names a busy VM takes the free one" uniterm-ui2 UNITERM_UI_VM=uniterm-ui
grep -qF "ignoring UNITERM_UI_VM" "$pool/out" || pool_fail "a run that names a VM was not told that it cannot"
touch "$pool/state/uniterm-ui2.on"
if pool_run >"$pool/out" 2>&1 || ! grep -qF "outside a test run" "$pool/out"; then
  pool_fail "a run did not stop when every VM was already running outside a test run"
fi
rm "$pool/state/uniterm-ui.on" "$pool/state/uniterm-ui2.on"

# An older copy of the script holds this lock, by this name, while it uses the first VM.
lock_ready="$pool/lock-ready"
lockf -k "$pool/locks/uniterm-ui-vm-$(id -u).lock" \
  /bin/bash -c 'touch "$1"; while [[ -e "$1" ]]; do sleep 0.05; done' _ "$lock_ready" &
pool_wait "the older run's lock is held" test -e "$lock_ready"
expect_pool_vm "a run takes turns with an older copy of the script" uniterm-ui2
expect_pool_vm "no run can skip the lock" uniterm-ui2 UNITERM_UI_VM=uniterm-ui UNITERM_UI_VM_LOCK_HELD=1
rm "$lock_ready"
wait

mv "$pool/state/uniterm-ui.vm" "$pool/state/gone"
expect_pool_vm "a listed VM that is gone is skipped" uniterm-ui2
grep -qF "which does not exist" "$pool/out" || pool_fail "a listed VM that is gone was not named"
mv "$pool/state/gone" "$pool/state/uniterm-ui.vm"
rm "$pool/state/uniterm-ui2.vm"
mv "$pool/list" "$pool/list-aside"
expect_pool_vm "a machine with no list uses one VM" uniterm-ui
echo "PASS: a UI run takes the first free VM in the list, and cannot name one"

# The VM cleanup must never delete a build folder someone still uses, since that costs a cold build.
builds="$scratch/vm-builds"
mkdir -p "$builds/.build" "$builds/elsewhere"
cp "$root/Makefile" "$builds/"
for name in swiftpm swiftpm-fuzz swiftpm-release swiftpm-release-c swiftpm-old swiftpm-named swiftpm-reused DerivedData; do
  mkdir "$builds/.build/$name"
  touch "$builds/.build/$name/.lock"
done
ln -s "$builds/elsewhere" "$builds/.build/swiftpm-link"
find "$builds/.build" "$builds/elsewhere" -exec touch -h -t 202001010000 {} +
touch "$builds/.build/swiftpm-reused/.lock"

/bin/bash "$root/scripts/ui-test-vm-clean-builds.sh" "$builds" test-package SWIFTPM_SCRATCH=.build/swiftpm-named \
  >"$builds/out" 2>&1 || { echo "FAIL: the VM build cleanup failed:" >&2; cat "$builds/out" >&2; exit 1; }
left="$(ls "$builds/.build" | tr '\n' ' ')"
expected="DerivedData swiftpm swiftpm-fuzz swiftpm-link swiftpm-named swiftpm-release swiftpm-release-c swiftpm-reused "
if [[ "$left" != "$expected" ]]; then
  echo "FAIL: the VM build cleanup: expected '$expected' to stay, got '$left'" >&2
  exit 1
fi

mkdir "$builds/.build/swiftpm-old"
touch -t 202001010000 "$builds/.build/swiftpm-old"
: >"$builds/Makefile"
if /bin/bash "$root/scripts/ui-test-vm-clean-builds.sh" "$builds" test-package >"$builds/out" 2>&1 ||
  [[ ! -d "$builds/.build/swiftpm-old" ]]; then
  echo "FAIL: the VM build cleanup went on without knowing the Makefile's folders" >&2
  exit 1
fi
echo "PASS: the VM build cleanup deletes only unused one-off folders"

# Setup copies the first VM's files, so the stand-in needs them.
mkdir -p "$pool/home/.tart/vms/uniterm-ui"
for name in config.json disk.img nvram.bin; do
  echo "$name" >"$pool/home/.tart/vms/uniterm-ui/$name"
done

pool_setup() {
  "${pool_env[@]}" "$@" /bin/bash "$pool/checkout/scripts/ui-test-setup.sh" vm >"$pool/out" 2>&1 </dev/null
}

pool_setup || pool_fail "setup with no VM count failed"
[[ ! -e "$pool/list" ]] || pool_fail "setup with no VM count wrote a list"
if pool_setup UI_TEST_VMS=3; then
  pool_fail "setup took three VMs"
fi
touch "$pool/state/uniterm-ui.on"
if pool_setup UI_TEST_VMS=2 || [[ -e "$pool/list" ]]; then
  pool_fail "setup cloned a running VM"
fi
rm "$pool/state/uniterm-ui.on"
pool_setup UI_TEST_VMS=2 || pool_fail "setup did not make the second VM"
[[ -e "$pool/home/.tart/vms/uniterm-ui2/disk.img" ]] || pool_fail "setup did not copy the first VM"
grep -qxF "uniterm-ui2 --random-mac" "$pool/state/set" || pool_fail "the second VM kept the first one's MAC address"
cmp -s "$pool/list" "$pool/list-aside" || pool_fail "setup did not list both VMs"
pool_setup UI_TEST_VMS=1 || pool_fail "setup did not go back to one VM"
[[ "$(cat "$pool/list")" == uniterm-ui ]] || pool_fail "setup for one VM left another listed"
echo "PASS: setup adds a second VM, and refuses to clone a running one"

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

# The UI test split divides classes by weight into contiguous ranges of the name-sorted list. A
# class whose weight midpoint lands exactly on a cut has one defined owner. This checks every shard
# and verifies the union covers all classes exactly once. With split_times set, the split reads it
# as the times file. Without it, every class weighs its test count.
split_times=""

expect_split() {
  local name="$1" total_shards="$2" fixture="$3"
  shift 3
  local expected_shards=("$@")

  local list="$scratch/split-list.txt"
  local count_file="$scratch/split-count.txt"
  local times=()
  printf '%s\n' "$fixture" >"$list"
  if [[ -n "$split_times" ]]; then
    printf '%s\n' "$split_times" >"$scratch/split-times.txt"
    times=("$scratch/split-times.txt")
  fi

  local all_classes="$(echo "$fixture" | awk '{print $1}' | LC_ALL=C sort)"
  local union=""

  for ((shard=0; shard<total_shards; shard++)); do
    local stdout
    stdout="$("$root/scripts/shard-ui-tests.sh" "$shard" "$total_shards" "$list" "$count_file" "${times[@]}")" || {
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
  local times=()
  printf '%s\n' "$fixture" >"$list"
  if [[ -n "$split_times" ]]; then
    printf '%s\n' "$split_times" >"$scratch/split-times.txt"
    times=("$scratch/split-times.txt")
  fi
  local output
  if output="$("$root/scripts/shard-ui-tests.sh" 0 "$total_shards" "$list" "$count_file" "${times[@]}" 2>&1)"; then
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

# Recorded times move the cut. By count, A and B would share shard 0. A's 30 s is half the 60 s
# total, so A's midpoint at 15 stays in shard 0 and B's at 35 crosses into shard 1.
split_times="# a comment line
A 30
B 10
C 10
D 10"
expect_split "recorded times move the cut" 2 "A 1
B 1
C 1
D 1" "A" "B C D"

# A class with no recorded time weighs its tests at the recorded seconds per test. A and B record
# 60 s over 2 tests, so C's 3 tests weigh 90 s, and A and B fit in shard 0 together. Weighing C by
# its count of 3 instead would push B into shard 1.
split_times="A 50
B 10"
expect_split "an unrecorded class weighs its tests at the recorded rate" 2 "A 1
B 1
C 3" "A B" "C"

# Seconds round up, so a class that took under a second still weighs one.
split_times="A 0.2
B 0.2
C 0.2"
expect_split "fractional seconds round up" 3 "A 1
B 1
C 1" "A" "B" "C"

split_times="A fast"
expect_split_error "an invalid times line fails" 1 "A 1" "invalid times line 1"
split_times=""

if "$root/scripts/shard-ui-tests.sh" 0 1 "$scratch/split-list.txt" "$scratch/split-count.txt" \
  "$scratch/no-such-times.txt" >/dev/null 2>&1; then
  echo "FAIL: a missing times file passed" >&2
  exit 1
fi
echo "PASS: a missing times file fails"

# The committed times file parses and names classes, so the shards CI runs are weighed by time.
if ! "$root/scripts/shard-ui-tests.sh" 0 1 "$scratch/split-list.txt" "$scratch/split-count.txt" \
  "$root/scripts/ui-test-class-times.txt" >/dev/null; then
  echo "FAIL: scripts/ui-test-class-times.txt does not parse" >&2
  exit 1
fi
echo "PASS: the committed times file parses"

# The follow-up step exists for a test step that its timeout stopped before it collected the kept
# log. A shard whose tests failed already collected one, and collecting again would replace it with
# a log whose window ends later. The step's script runs against a fake collector that records its
# calls, so the test proves what the workflow's own script does, not GitHub's scheduling of it.
followup_script() {
  awk '
    /- name: Collect the kept log if the shard did not keep one/ { found = 1; next }
    found && /^        run: \|$/ { body = 1; next }
    body && /^$/ { print; next }
    body && /^          / { sub(/^          /, ""); print; next }
    body { exit }
  ' "$root/.github/workflows/ci.yml" | sed 's/\${{ matrix.shard }}/0/g'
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

# Checks the app job's time budget in a workflow file, as the job's comment in ci.yml lays it out.
#
# Setup is the steps before the first named step, and runs inside a fixed 5-minute budget. Every
# step after setup, named or not, carries its own timeout-minutes. Those limits plus setup's budget
# equal the job's limit.
#
# Prints each problem, or nothing when the budget holds.
app_budget_problem() {
  awk -v setup=5 '
    function check() {
      if (step != "" && !bounded) { print "the step \"" step "\" has no timeout-minutes"; bad = 1 }
    }
    /^  app:$/ { job = 1; next }
    job && /^  [^ ]/ { exit }
    !job { next }
    /^    timeout-minutes:/ { limit = $2; next }
    /^      - / {
      check()
      if ($2 == "name:") { after_setup = 1 }
      step = ""; bounded = 0
      if (after_setup) { step = substr($0, index($0, $2) + length($2) + 1) }
      next
    }
    step != "" && /^        timeout-minutes:/ { bounded = 1; sum += $2 }
    END {
      check()
      if (bad) exit
      if (limit == "") { print "the app job has no timeout-minutes"; exit }
      if (setup + sum != limit) print "setup " setup " plus the step limits " sum " is not the job limit " limit
    }
  ' "$1"
}

expect_budget() {
  local name="$1" file="$2" expected="$3" problem
  problem="$(app_budget_problem "$file")"
  if [[ "$problem" != "$expected" ]]; then
    echo "FAIL: $name: expected \"$expected\", got \"$problem\"" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_budget "the app job's step limits add up to its limit" "$root/.github/workflows/ci.yml" ""

sed '/- name: Keep the UI test results/,/uses:/{/timeout-minutes:/d;}' \
  "$root/.github/workflows/ci.yml" >"$scratch/ci-unbounded.yml"
expect_budget "a named app step with no limit is caught" "$scratch/ci-unbounded.yml" \
  'the step "Keep the UI test results" has no timeout-minutes'

awk '/^  # The offline rebuild proves/ && !done { print "      - uses: actions/upload-artifact@v0"; print ""; done = 1 } { print }' \
  "$root/.github/workflows/ci.yml" >"$scratch/ci-unnamed.yml"
expect_budget "an unnamed app step after setup with no limit is caught" "$scratch/ci-unnamed.yml" \
  'the step "actions/upload-artifact@v0" has no timeout-minutes'

awk '/^  app:$/ { job = 1 } job && /^    timeout-minutes:/ { print "    timeout-minutes: 121"; job = 0; next } { print }' \
  "$root/.github/workflows/ci.yml" >"$scratch/ci-over.yml"
expect_budget "a job limit that is not the step limits plus setup is caught" "$scratch/ci-over.yml" \
  "setup 5 plus the step limits 125 is not the job limit 121"

# gh 2.108 refuses to print a response that holds a terminal escape sequence unless it gets
# --allow-escape-sequences, and CI job logs hold such sequences. The fake gh programs source this guard
# to behave the same way. FAKE_GH_FLAG says what the installed gh knows: "known" lists the flag in its
# help, "unknown" is an older gh that lists nothing and fails when it is passed the flag, and "nohelp"
# is an older gh whose help query fails as well. The flag belongs on log reads only.
#
# The real help lists the flag early and runs on for kilobytes. A caller that stops reading at the
# match closes the pipe on gh, which then fails, so the fake's help runs on past what a pipe holds.
export FAKE_GH_GUARD="$scratch/fake-gh-guard.sh"
cat >"$FAKE_GH_GUARD" <<'GUARD'
fake_gh_help() {
  [[ "${FAKE_GH_FLAG:-known}" != nohelp ]] || exit 2
  echo "      --jq expression   Filter fields with a jq expression"
  if [[ "${FAKE_GH_FLAG:-known}" == known ]]; then
    echo "      --allow-escape-sequences[=true|false]   Print escape sequences as they are"
  fi

  local line
  for line in $(seq 2000); do
    printf '      --option-%04d   A flag that fills the help, so its output outgrows the pipe buffer.\n' "$line"
  done
  exit 0
}

fake_gh_guard() {
  local is_log="$1" file="$2" arg given=0
  shift 2

  for arg in "$@"; do
    [[ "$arg" != --allow-escape-sequences* ]] || given=1
  done

  if ((given)); then
    if [[ "$is_log" != 1 || "${FAKE_GH_FLAG:-known}" != known ]]; then
      echo "unknown flag: --allow-escape-sequences" >&2
      exit 1
    fi
  elif [[ "$is_log" == 1 && "${FAKE_GH_FLAG:-known}" == known ]] && grep -q $'\033' "$file"; then
    echo "the response contains terminal escape sequences; pass --allow-escape-sequences to output it anyway" >&2
    exit 1
  fi
}
GUARD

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
source "$FAKE_GH_GUARD"
[[ "$2" != --help ]] || fake_gh_help
is_log=0
path="${2#repos/example/repo/}"
case "$path" in
  actions/runs\?*page=1) file=runs.json ;;
  actions/runs\?*) file=empty-runs.json ;;
  actions/runs/*/attempts/*/jobs\?*)
    path="${path#actions/runs/}"
    file="jobs-${path%%/*}-$(sed -E 's|.*/attempts/([0-9]+)/.*|\1|' <<<"$path").json"
    ;;
  actions/jobs/*/logs)
    path="${path#actions/jobs/}"
    file="log-${path%%/*}.txt"
    is_log=1
    ;;
  *) exit 2 ;;
esac
[[ -f "$FAKE_EVIDENCE/$file" ]] || exit 1
fake_gh_guard "$is_log" "$FAKE_EVIDENCE/$file" "${@:3}"
if [[ "${3:-}" == --jq ]]; then
  jq -r "$4" "$FAKE_EVIDENCE/$file"
else
  cat "$FAKE_EVIDENCE/$file"
fi
FAKE
chmod +x "$evidence_gh"

evidence_job() {
  local id="$1" shard="$2" conclusion="$3" started="$4" completed="$5"
  printf '{"id":%s,"name":"app (%s)","conclusion":"%s","started_at":"%s","completed_at":"%s"}' \
    "$id" "$shard" "$conclusion" "$started" "$completed"
}

evidence_log() {
  local job="$1" test="$2" result="$3"
  printf "\033[36;1m2026-11-27T00:00:00.0000000Z Test Case '-[uniterm_UITests.%s]' %s (1.000 seconds).\033[0m\n" \
    "$test" "$result" >>"$evidence/log-$job.txt"
}

# Another test's lines share the logs, and the report must ignore them.
other="LauncherUITests testAShortPaneKeepsTheFilterBoxAndScrollsToTheLastEntry"
shortcut="ShortcutOwnershipUITests testARemapOntoAnAppletKeyWinsAndWarnsOnce"
printf '{"workflow_runs":[]}' >"$evidence/empty-runs.json"
printf '# Flaky Tests\n\n## Potential\n\n### An entry with no Count line\n\n- Seen: once.\n' >"$evidence/flaky-none.md"

# Run 1 failed the shortcut test. Run 2 failed a shard and reran it. Run 3's first shard was
# cancelled, and its log is gone. Only run 5 counts toward the second first-try measurement:
# run 2 is too early, run 6 is a push, run 7 was cancelled, run 8 ran no app job, and run 9 ran a
# subset of the tests. Run 10 changed only documents and run 11 ran only package tests, and GitHub lists
# each job they skipped under the workflow's unexpanded name. Run 12 is a nightly run, whose shard
# failed the shortcut test.
cat >"$evidence/runs.json" <<'RUNS'
{"workflow_runs":[
  {"id":1,"name":"ci","run_attempt":1,"created_at":"2026-11-27T09:00:00Z"},
  {"id":2,"name":"ci","run_attempt":2,"event":"pull_request","conclusion":"success","created_at":"2026-11-27T11:00:00Z"},
  {"id":3,"name":"ci","run_attempt":1,"created_at":"2026-11-27T12:00:00Z"},
  {"id":4,"name":"other","run_attempt":1,"created_at":"2026-11-27T12:00:00Z"},
  {"id":5,"name":"ci","run_attempt":1,"event":"pull_request","conclusion":"success","created_at":"2026-12-06T09:00:00Z"},
  {"id":6,"name":"ci","run_attempt":1,"event":"push","conclusion":"success","created_at":"2026-12-06T10:00:00Z"},
  {"id":7,"name":"ci","run_attempt":1,"event":"pull_request","conclusion":"cancelled","created_at":"2026-12-06T11:00:00Z"},
  {"id":8,"name":"ci","run_attempt":1,"event":"pull_request","conclusion":"success","created_at":"2026-12-06T12:00:00Z"},
  {"id":9,"name":"ci","run_attempt":1,"event":"pull_request","conclusion":"success","created_at":"2026-12-06T13:00:00Z"},
  {"id":10,"name":"ci","run_attempt":1,"event":"pull_request","conclusion":"success","created_at":"2026-12-06T14:00:00Z"},
  {"id":11,"name":"ci","run_attempt":1,"event":"pull_request","conclusion":"success","created_at":"2026-12-06T15:00:00Z"},
  {"id":12,"name":"nightly","run_attempt":1,"event":"schedule","conclusion":"failure","created_at":"2026-12-06T16:00:00Z"}]}
RUNS
skipped_app='{"id":0,"name":"app (${{ matrix.label }})","conclusion":"skipped","started_at":"2026-12-06T14:00:00Z","completed_at":"2026-12-06T14:00:00Z"}'
printf '{"jobs":[%s,{"id":0,"name":"package (${{ matrix.label }})","conclusion":"skipped","started_at":"2026-12-06T14:00:00Z","completed_at":"2026-12-06T14:00:00Z"}]}' \
  "$skipped_app" >"$evidence/jobs-10-1.json"
printf '{"jobs":[{"id":110,"name":"package (0, subset)","conclusion":"success","started_at":"2026-12-06T15:00:00Z","completed_at":"2026-12-06T15:10:00Z"},%s]}' \
  "$skipped_app" >"$evidence/jobs-11-1.json"
printf '{"jobs":[{"id":120,"name":"full / app (0)","conclusion":"failure","started_at":"2026-12-06T16:00:00Z","completed_at":"2026-12-06T16:10:00Z"}]}' \
  >"$evidence/jobs-12-1.json"
printf '{"jobs":[{"id":90,"name":"app (0, subset)","conclusion":"success","started_at":"2026-12-06T13:00:00Z","completed_at":"2026-12-06T13:10:00Z"}]}' \
  >"$evidence/jobs-9-1.json"
printf '{"jobs":[{"id":9,"name":"package","conclusion":"success","started_at":"2026-11-27T09:00:00Z","completed_at":"2026-11-27T09:20:00Z"},%s]}' \
  "$(evidence_job 10 0 failure 2026-11-27T09:00:00Z 2026-11-27T09:12:00Z)" >"$evidence/jobs-1-1.json"
printf '{"jobs":[%s,%s]}' \
  "$(evidence_job 20 0 success 2026-11-27T11:00:00Z 2026-11-27T11:10:00Z)" \
  "$(evidence_job 21 1 failure 2026-11-27T11:00:00Z 2026-11-27T11:12:00Z)" >"$evidence/jobs-2-1.json"
printf '{"jobs":[%s,%s]}' \
  "$(evidence_job 22 0 success 2026-11-27T11:00:00Z 2026-11-27T11:10:00Z)" \
  "$(evidence_job 23 1 success 2026-11-27T11:30:00Z 2026-11-27T11:42:00Z)" >"$evidence/jobs-2-2.json"
printf '{"jobs":[%s,%s]}' \
  "$(evidence_job 30 0 cancelled 2026-11-27T12:00:00Z 2026-11-27T12:40:00Z)" \
  "$(evidence_job 31 1 success 2026-11-27T12:00:00Z 2026-11-27T12:10:00Z)" >"$evidence/jobs-3-1.json"
for late in 5 6 7; do
  printf '{"jobs":[%s]}' \
    "$(evidence_job "${late}0" 0 success 2026-12-06T09:00:00Z 2026-12-06T09:10:00Z)" >"$evidence/jobs-$late-1.json"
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
evidence_log 120 "$shortcut" failed

expect_evidence() {
  local name="$1" expected="$2"
  CI_WAITING_EVIDENCE_GH="$evidence_gh" CI_WAITING_EVIDENCE_REPO=example/repo FAKE_EVIDENCE="$evidence" \
    CI_WAITING_EVIDENCE_CACHE="$scratch/evidence-cache-$RANDOM" \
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

expect_evidence "a shortcut test failure fires" "FIRED: read each failed shard's kept log for the Cmd-T events."
if [[ "$(grep -A1 -F "FIRED: read each failed" "$scratch/evidence-out" | tail -n 1)" != "  run 1 attempt 1, app (0)" ]]; then
  echo "FAIL: a shortcut test failure fires: the run listed under FIRED is not run 1 attempt 1, app (0)" >&2
  cat "$scratch/evidence-out" >&2
  exit 1
fi
expect_evidence "a nightly run's shortcut test failure fires too" "  run 12 attempt 1, full / app (0)"
if grep -qF 'matrix.label' "$scratch/evidence-out"; then
  echo "FAIL: a skipped job is listed as one whose log GitHub would not serve" >&2
  cat "$scratch/evidence-out" >&2
  exit 1
fi
echo "PASS: a skipped job is not read"
expect_evidence "a job with no log is listed apart, not judged" \
  "Logs GitHub would not serve, so these jobs are not read above:"
FAKE_GH_FLAG=unknown expect_evidence "a gh that does not know the escape flag still reads the logs" \
  "FIRED: read each failed shard's kept log for the Cmd-T events."
FAKE_GH_FLAG=nohelp expect_evidence "a gh whose help query fails still reads the logs" \
  "FIRED: read each failed shard's kept log for the Cmd-T events."

# The script's own start moves with each measurement, so the fixture names the start its runs sit around.
export CI_WAITING_EVIDENCE_REMEASURE_SINCE=2026-12-05T19:08:00Z
expect_evidence "only a finished pull request run that ran the tests after the last measurement counts" \
  "WAITING: 1 of 50."
CI_WAITING_EVIDENCE_REMEASURE_RUNS=1 expect_evidence "enough later pull request runs fire the next measurement" \
  "FIRED: 1 of 1. Run make ci-first-try-report"
unset CI_WAITING_EVIDENCE_REMEASURE_SINCE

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

if ! grep -qF -- "category == 'appearance'" "$scratch/collector-predicate"; then
  echo "FAIL: the kept log's predicate does not select the app's appearance lines" >&2
  cat "$scratch/collector-predicate" >&2
  exit 1
fi
echo "PASS: the kept log's predicate selects the app's appearance lines"

# A fresh checkout has no test build folder yet. The runner must create the kept log's folder before it
# writes the start time there. A stub `swift` stands in for the GUI session check, and a held lock skips
# the screen lock, so only the setup runs.
runner_bin="$scratch/runner-bin"
mkdir -p "$runner_bin"
printf '#!/usr/bin/env bash\nexit 0\n' >"$runner_bin/swift"
chmod +x "$runner_bin/swift"

# A stub `log` serves the after-run list its window from a fixture file, or fails as `log show` can.
# It also serves each line the stub `logger` wrote, as the system log would, unless the window has
# aged out.
cat >"$runner_bin/log" <<'STUB'
#!/usr/bin/env bash
if [[ -n "${RUNNER_LOG_FAIL:-}" ]]; then
  echo "log: Cannot open the log store" >&2
  exit 64
fi
cat "${RUNNER_LOG_FIXTURE:-/dev/null}"
if [[ -z "${RUNNER_LOG_AGED_OUT:-}" ]]; then
  cat "${RUNNER_LOGGER_FILE:-/dev/null}"
fi
STUB
chmod +x "$runner_bin/log"

cat >"$runner_bin/logger" <<'STUB'
#!/usr/bin/env bash
printf '2026-12-17 20:00:00.000 Df logger[100:200] %s\n' "$*" >>"${RUNNER_LOGGER_FILE:-/dev/null}"
STUB
chmod +x "$runner_bin/logger"
export RUNNER_LOGGER_FILE="$scratch/runner-logger"

# The record's process table, from a fixture file. With none, only launchd runs.
cat >"$runner_bin/ps" <<'STUB'
#!/usr/bin/env bash
if [[ -n "${RUNNER_PS_FIXTURE:-}" ]]; then
  cat "$RUNNER_PS_FIXTURE"
else
  echo "    1     0 Thu Dec 17 08:00:00 2026     /sbin/launchd"
fi
STUB
chmod +x "$runner_bin/ps"

cat >"$runner_bin/launchctl" <<'STUB'
#!/usr/bin/env bash
cat "${RUNNER_LAUNCHCTL_FIXTURE:-/dev/null}"
STUB
chmod +x "$runner_bin/launchctl"

runner_kept_log="$scratch/fresh-checkout/DerivedData-test/ui-test-kept-log.txt.gz"
if ! PATH="$runner_bin:$PATH" UNITERM_UI_LOCK_HELD=1 UNITERM_UI_LOCK_FILE="$scratch/runner.lock" \
  UNITERM_UI_KEPT_LOG="$runner_kept_log" UNITERM_UI_PRODUCTS="$reach_products" \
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

# Every run ends with the list of processes outside the build that it reached, on every exit path.
# The list goes to stderr, since test-app-shard keeps the runner's stdout as its class list.
{
  reach_test 20:07:17.530 95231 "$cc_test"
  reach_got 20:07:21.043 com.google.Chrome "/Applications/Google Chrome.app" 4023
  reach_endpoint 20:07:21.054 95231 4023
} >"$scratch/runner-reaches"
{
  reach_mark 20:07:00.000 95231 "Runner bundle: $reach_runner"
  reach_mark 20:07:00.100 95231 "Launched uniterm"
} >"$scratch/runner-reworded"

run_runner() {
  local status=0
  rm -rf "$UNITERM_UI_RECORD_DIR"
  PATH="$runner_bin:$PATH" UNITERM_UI_LOCK_HELD=1 UNITERM_UI_LOCK_FILE="$scratch/runner.lock" \
    bash "$root/scripts/run-ui-tests.sh" "$@" >"$scratch/runner-stdout" 2>"$scratch/runner-stderr" || status=$?
  echo "$status"
}

expect_runner() {
  local name="$1" want="$2" actual="$3" expected="$4"
  if [[ "$actual" != "$want" ]] || ! grep -qF -- "$expected" "$scratch/runner-stderr" ||
    [[ -s "$scratch/runner-stdout" ]]; then
    echo "FAIL: $name: expected exit $want, \"$expected\" on stderr, and nothing on stdout; got exit $actual" >&2
    echo "stdout:" >&2
    cat "$scratch/runner-stdout" >&2
    echo "stderr:" >&2
    cat "$scratch/runner-stderr" >&2
    exit 1
  fi
  echo "PASS: $name"
}

status="$(UNITERM_UI_PRODUCTS="$reach_products" RUNNER_LOG_FIXTURE="$scratch/runner-reaches" run_runner true)"
expect_runner "a passing run lists its reach outside the build on stderr and passes" 0 "$status" \
  "com.google.Chrome, pid 4023, /Applications/Google Chrome.app"

status="$(UNITERM_UI_PRODUCTS="$reach_products" RUNNER_LOG_FIXTURE="$scratch/runner-reaches" run_runner false)"
expect_runner "a failing run still lists its reaches" 1 "$status" "com.google.Chrome, pid 4023"

status="$(UNITERM_UI_PRODUCTS="$reach_products" RUNNER_LOG_FIXTURE="$scratch/runner-reworded" run_runner true)"
expect_runner "a passing run fails when uniterm launched and no endpoint line was logged" 1 "$status" \
  "the after-run list of reached processes failed"

status="$(UNITERM_UI_PRODUCTS="$reach_products" RUNNER_LOG_FAIL=1 run_runner true)"
expect_runner "a passing run fails when the log cannot be read" 1 "$status" "could not read the run's log"

status="$(UNITERM_UI_PRODUCTS="" run_runner true)"
expect_runner "a run with no products folder named fails" 1 "$status" "UNITERM_UI_PRODUCTS does not name"

# An unanswered or declined Touch ID prompt is not a missing permission, so the runner must not send
# the user to the Accessibility settings for one.
cat >"$scratch/runner-says" <<'FAKE'
#!/usr/bin/env bash
echo "$1"
exit 1
FAKE
chmod +x "$scratch/runner-says"

expect_start_failure() {
  local name="$1" output="$2" expected="$3" unexpected="$4" status
  status="$(UNITERM_UI_PRODUCTS="$reach_products" run_runner "$scratch/runner-says" "$output")"
  if [[ "$status" != 1 ]] || ! grep -qF -- "$expected" "$scratch/runner-stderr" ||
    grep -qF -- "$unexpected" "$scratch/runner-stderr"; then
    echo "FAIL: $name: expected exit 1 and \"$expected\" without \"$unexpected\"; got exit $status" >&2
    cat "$scratch/runner-stderr" >&2
    exit 1
  fi
  echo "PASS: $name"
}

expect_start_failure "an unanswered Touch ID prompt is named as one" \
  "Timed out while enabling automation mode." "Touch ID prompt was not answered" "Accessibility"
expect_start_failure "a declined Touch ID prompt is named as one" \
  "Failed to initialize for UI testing: Authentication canceled. Canceled by user." \
  "Touch ID prompt was declined" "Accessibility"
expect_start_failure "a run that is not authorized still names the Accessibility permission" \
  "Not authorized for performing UI testing actions." "Grant Accessibility permission" "Touch ID"

# A signal reaches the runner while its test command still runs. Two fifos hold the fake command, so
# the test needs no sleep. SIGTERM ends the command with the runner, so only the SIGKILL case, which
# runs no trap, releases it.
mkfifo "$scratch/runner-ready" "$scratch/runner-release"
cat >"$scratch/runner-wait" <<'FAKE'
#!/usr/bin/env bash
echo ready >"$1"
read -r _ <"$2"
FAKE
chmod +x "$scratch/runner-wait"

# The record of reached apps reads the process table from `ps`, and tells the apps by their bundle's
# Info.plist. The fake apps live in the scratch folder, so no real app's bundle decides a fixture.
uid="$(id -u)"
apps="$scratch/apps"
# Arguments: the app's name, its bundle ID, and any more Info.plist keys, as plist XML.
fake_app() {
  local dir="$apps/$1.app"
  mkdir -p "$dir/Contents/MacOS"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string>%s</dict></plist>\n' \
    "$2" "${3:-}" >"$dir/Contents/Info.plist"
  echo "$dir/Contents/MacOS/$1"
}
chrome_exe="$(fake_app "Google Chrome" com.google.Chrome)"
cc_exe="$(fake_app ControlCenter com.apple.controlcenter)"
palette_exe="$(fake_app CharacterPalette com.apple.CharacterPaletteIM)"
other_exe="$(fake_app Other com.example.Other)"
wezterm_exe="$(fake_app WezTerm com.github.wez.wezterm)"
menulet_exe="$(fake_app Menulet com.example.Menulet '<key>LSUIElement</key><true/>')"

ps_row() {
  printf '%6s %5s %s     %s\n' "$1" "$2" "$3" "$4"
}

lstart_epoch() {
  LC_ALL=C date -j -f '%a %b %d %H:%M:%S %Y' "$1" +%s
}

daemon_a_start="Thu Dec 17 19:00:00 2026"
chrome_start="Thu Dec 17 20:00:00 2026"
cc_start="Thu Dec 17 08:01:00 2026"
daemon_a_epoch="$(lstart_epoch "$daemon_a_start")"
chrome_epoch="$(lstart_epoch "$chrome_start")"
cc_epoch="$(lstart_epoch "$cc_start")"

# Daemon A reached the apps. Daemon B is the one a restart starts, about an hour after A's last run.
{
  ps_row 1 0 "Thu Dec 17 08:00:00 2026" /sbin/launchd
  ps_row 95534 "$uid" "$daemon_a_start" /usr/libexec/testmanagerd
  ps_row 4023 "$uid" "$chrome_start" "$chrome_exe"
  ps_row 1086 "$uid" "$cc_start" "$cc_exe"
} >"$scratch/ps-daemon-a"
{
  ps_row 1 0 "Thu Dec 17 08:00:00 2026" /sbin/launchd
  ps_row 96000 "$uid" "Thu Dec 17 21:09:30 2026" /usr/libexec/testmanagerd
  ps_row 4023 "$uid" "$chrome_start" "$chrome_exe"
  ps_row 1086 "$uid" "$cc_start" "$cc_exe"
  ps_row 1200 "$uid" "$cc_start" "$palette_exe"
  ps_row 1300 "$uid" "$cc_start" "$other_exe"
  ps_row 1400 "$uid" "$cc_start" "$wezterm_exe"
  ps_row 1500 "$uid" "$cc_start" "$menulet_exe"
} >"$scratch/ps-daemon-b"
{
  ps_row 1 0 "Thu Dec 17 08:00:00 2026" /sbin/launchd
  ps_row 4023 "$uid" "$chrome_start" "$chrome_exe"
  ps_row 1086 "$uid" "$cc_start" "$cc_exe"
} >"$scratch/ps-no-daemon"
{
  ps_row 1 0 "Thu Dec 17 08:00:00 2026" /sbin/launchd
  ps_row 95534 "$uid" "$daemon_a_start" /usr/libexec/testmanagerd
} >"$scratch/ps-apps-quit"
{
  ps_row 1 0 "Thu Dec 17 08:00:00 2026" /sbin/launchd
  ps_row 95534 "$uid" "$daemon_a_start" /usr/libexec/testmanagerd
  ps_row 4023 "$uid" "Thu Dec 17 20:08:00 2026" "$chrome_exe"
} >"$scratch/ps-pid-reused"

record_file="$UNITERM_UI_RECORD_DIR/record.json"

expect_record_json() {
  local name="$1" filter="$2"
  if ! jq -e "$filter" "$record_file" >/dev/null; then
    echo "FAIL: $name: the record does not satisfy $filter" >&2
    cat "$record_file" >&2
    exit 1
  fi
  echo "PASS: $name"
}

PATH="$runner_bin:$PATH" UNITERM_UI_LOCK_HELD=1 UNITERM_UI_LOCK_FILE="$scratch/runner.lock" \
  UNITERM_UI_PRODUCTS="$reach_products" RUNNER_LOG_FIXTURE="$scratch/runner-reaches" \
  RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" \
  bash "$root/scripts/run-ui-tests.sh" "$scratch/runner-wait" "$scratch/runner-ready" "$scratch/runner-release" \
  >"$scratch/runner-stdout" 2>"$scratch/runner-stderr" &
runner_pid=$!
read -r _ <"$scratch/runner-ready"
kill -TERM "$runner_pid"
status=0
wait "$runner_pid" || status=$?
expect_runner "a run ended by SIGTERM still lists its reaches" 143 "$status" "com.google.Chrome, pid 4023"
expect_record_json "a run ended by SIGTERM writes its reaches to the record from the exit trap" \
  "(.format == 1) and (.entries | length == 1) and (.entries[0] | .bundle == \"com.google.Chrome\" and .pid == 4023
     and .start == $chrome_epoch and .daemon_pid == 95534 and .daemon_start == $daemon_a_epoch)"
if compgen -G "$UNITERM_UI_RECORD_DIR/markers/*.json" >/dev/null; then
  echo "FAIL: a run that recorded its reaches left its marker" >&2
  exit 1
fi
echo "PASS: a run that recorded its reaches clears its marker"

# A run ended by SIGKILL runs no trap. Its marker stays, and the next start reads that run's window
# before it checks the record. Daemon A is gone by then, so the start warns about its reach into Chrome.
rm -rf "$UNITERM_UI_RECORD_DIR"
PATH="$runner_bin:$PATH" UNITERM_UI_LOCK_HELD=1 UNITERM_UI_LOCK_FILE="$scratch/runner.lock" \
  UNITERM_UI_PRODUCTS="$reach_products" RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" \
  bash "$root/scripts/run-ui-tests.sh" "$scratch/runner-wait" "$scratch/runner-ready" "$scratch/runner-release" \
  >"$scratch/runner-stdout" 2>"$scratch/runner-stderr" &
runner_pid=$!
read -r _ <"$scratch/runner-ready"
kill -KILL "$runner_pid"
echo release >"$scratch/runner-release"
wait "$runner_pid" 2>/dev/null || true
if ! compgen -G "$UNITERM_UI_RECORD_DIR/markers/*.json" >/dev/null; then
  echo "FAIL: a run ended by SIGKILL left no marker" >&2
  exit 1
fi
echo "PASS: a run ended by SIGKILL leaves its marker"

record_step() {
  local status=0
  PATH="$runner_bin:$PATH" python3 "$root/scripts/ui-run-record.py" "$@" --record "$UNITERM_UI_RECORD_DIR" \
    --products "$reach_products" >"$scratch/record-out" 2>"$scratch/record-err" || status=$?
  echo "$status"
}

expect_record() {
  local name="$1" want="$2" actual="$3" expected="$4" absent="${5:-}"
  if [[ "$actual" != "$want" ]] || { [[ -n "$expected" ]] && ! grep -qF -- "$expected" "$scratch/record-err"; } ||
    { [[ -n "$absent" ]] && grep -qF -- "$absent" "$scratch/record-err"; }; then
    echo "FAIL: $name: expected exit $want with \"$expected\"${absent:+ and no \"$absent\"}, got exit $actual" >&2
    cat "$scratch/record-err" >&2
    exit 1
  fi
  echo "PASS: $name"
}

# Each step the record names for an app is the line under that app.
expect_step() {
  local name="$1" app="$2" step="$3"
  if ! grep -F -A1 -- "$app" "$scratch/record-err" | grep -qF -- "$step"; then
    echo "FAIL: $name: no \"$step\" under \"$app\"" >&2
    cat "$scratch/record-err" >&2
    exit 1
  fi
  echo "PASS: $name"
}

status="$(RUNNER_LOG_FIXTURE="$scratch/runner-reaches" RUNNER_PS_FIXTURE="$scratch/ps-daemon-b" record_step start --since 1)"
expect_record "the next start records a killed run's window, warns about its reach, and runs" 0 "$status" \
  "com.google.Chrome, pid 4023, /Applications/Google Chrome.app, reached by testmanagerd pid 95534"
expect_record_json "a reach whose daemon is gone is recorded with no daemon start time" \
  '(.entries | length == 1) and (.entries[0] | .pid == 4023 and (has("daemon_start") | not))'
marker_files=("$UNITERM_UI_RECORD_DIR"/markers/*.json)
if [[ "${#marker_files[@]}" != 1 || "${marker_files[0]}" != "$(cat "$scratch/record-out")" ]]; then
  echo "FAIL: a marker whose window was recorded stayed, or the start left none of its own" >&2
  exit 1
fi
echo "PASS: a marker goes once its window is recorded"

# A marker whose window cannot be read stays, and the run refuses. The witness line is the one a run
# logs at its start. A window whose witness the log no longer holds has aged out.
rm -rf "$UNITERM_UI_RECORD_DIR"
mkdir -p "$UNITERM_UI_RECORD_DIR/markers"
kept_marker="$UNITERM_UI_RECORD_DIR/markers/run-1-1-kept.json"
printf '{"format": 1, "since": 1, "products": ["%s"], "token": "kept-token"}\n' "$reach_products" >"$kept_marker"

status="$(RUNNER_LOG_FAIL=1 RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 2)"
expect_record "a start that cannot read a leftover window refuses and keeps the marker" 1 "$status" \
  "its window cannot be read: the log could not be read"
[[ -e "$kept_marker" ]] || { echo "FAIL: a failed read removed the marker" >&2; exit 1; }

printf '2026-12-17 20:00:00.000 Df logger[100:200] uniterm UI run window start kept-token\n' >>"$RUNNER_LOGGER_FILE"
status="$(RUNNER_LOG_AGED_OUT=1 RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 2)"
expect_record "a start whose leftover window aged out of the log refuses, says so, and keeps the marker" 1 \
  "$status" "so that window has aged out of the system log"
[[ -e "$kept_marker" ]] || { echo "FAIL: an aged-out window removed the marker" >&2; exit 1; }
expect_record "the refusal says when the marker is safe to delete" 1 "$status" "safe to delete then"

status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 2)"
expect_record "a start that reads the leftover window passes and clears the marker" 0 "$status" "" "error"
[[ ! -e "$kept_marker" ]] || { echo "FAIL: a read window kept its marker" >&2; exit 1; }
[[ -e "$(cat "$scratch/record-out")" ]] || { echo "FAIL: the start's marker does not exist" >&2; exit 1; }
echo "PASS: a start prints its own marker on stdout"

# A finish whose own log line is gone warns, since a SIGKILL would then leave a window the next start
# reads as aged out.
own_marker="$(cat "$scratch/record-out")"
cp "$own_marker" "$scratch/own-marker.json"
status="$(RUNNER_LOG_AGED_OUT=1 RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" \
  record_step finish --since 2 --marker "$own_marker")"
expect_record "a finish whose own log line is missing warns" 0 "$status" \
  "warning: the log holds no 'uniterm UI run window start' line for this run"

# SIGTERM releases the screen lock while the trap still runs, so a queued run's start can read the
# trap's marker as a leftover first. The trap then says so, and does not warn about its log line.
cp "$scratch/own-marker.json" "$own_marker"
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 3)"
expect_record "a queued start reads a marker its trap has not cleared yet" 0 "$status" "" "error"
[[ ! -e "$own_marker" ]] || { echo "FAIL: the queued start kept the trap's marker" >&2; exit 1; }
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step finish --since 2 --marker "$own_marker")"
expect_record "a finish whose marker another run read says so and does not warn" 0 "$status" \
  "This run's marker was already read by another run" "warning"

# The fourth crash: WezTerm was reached under one daemon, and crashed at the end of the third run
# under the next. Here two runs under daemon B reach nothing outside the build, and the apps that
# daemon A reached are still named. A record that kept only the last run's daemon would name nothing.
{
  reach_test 20:07:17.530 95231 "$cc_test"
  reach_session 20:07:21.040 95231 "com.google.Chrome@/Applications/Google Chrome.app" "google chrome" 4023 regular
  reach_endpoint 20:07:21.054 95231 4023
  reach_session 20:07:22.148 95231 "com.apple.controlcenter@/System/Library/CoreServices/ControlCenter.app" controlcenter 1086
  reach_endpoint 20:07:22.150 95231 1086
} >"$scratch/record-reaches"
reach_test 21:20:00.000 95231 "$cc_test" >"$scratch/record-own"
printf '%s\n' "gui/$uid = {" "	services = {" \
  "		    1086      - 	com.apple.controlcenter" \
  "		    4023      - 	application.com.google.Chrome.1234.5678" \
  "		    1200      - 	application.com.apple.CharacterPaletteIM.1.2" \
  "		    1400      - 	application.com.github.wez.wezterm.3.4" \
  "		    1500      - 	application.com.example.Menulet.5.6" \
  "		       0      - 	com.apple.notrunning" \
  "	}" "}" >"$scratch/launchctl-services"
export RUNNER_LAUNCHCTL_FIXTURE="$scratch/launchctl-services"

rm -rf "$UNITERM_UI_RECORD_DIR"
status="$(RUNNER_LOG_FIXTURE="$scratch/record-reaches" RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" \
  record_step finish --since 1 --marker "$UNITERM_UI_RECORD_DIR/markers/none.json")"
expect_record "a run that reached apps outside the build says to reopen them now" 0 "$status" \
  "Reopen each app below now, while its one automation session is harmless"
expect_step "the reopen step for a regular app is to quit and reopen it" "com.google.Chrome, pid 4023" \
  "To reopen it, quit it and open it again."
expect_step "the reopen step for a launchd job restarts it" "com.apple.controlcenter, pid 1086" \
  "To reopen it, restart it with: launchctl kickstart -k gui/$uid/com.apple.controlcenter."
expect_record_json "the record keeps each app with the daemon that reached it" \
  "(.entries | length == 2) and all(.entries[]; .daemon_pid == 95534 and .daemon_start == $daemon_a_epoch)
     and (.entries | map(.pid) | sort == [1086, 4023])"

status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 2)"
expect_record "a start under the daemon that reached the apps passes" 0 "$status" "" "error"
rm -rf "$UNITERM_UI_RECORD_DIR/markers"

for run in first second; do
  status="$(RUNNER_LOG_FIXTURE="$scratch/record-own" RUNNER_PS_FIXTURE="$scratch/ps-daemon-b" \
    record_step finish --since 3 --marker "$UNITERM_UI_RECORD_DIR/markers/none.json")"
  expect_record "the $run run under the next daemon records nothing new" 0 "$status" "" "Reopen"
done
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-b" record_step start --since 4)"
expect_record "after two runs under the next daemon, the start still warns about Chrome" 0 "$status" \
  "com.google.Chrome, pid 4023, /Applications/Google Chrome.app, reached by testmanagerd pid 95534"
expect_record "after two runs under the next daemon, the start still warns about Control Center" 0 "$status" \
  "com.apple.controlcenter, pid 1086"
expect_record "the warning names the current daemon" 0 "$status" "The current testmanagerd is pid 96000."
[[ -e "$(cat "$scratch/record-out")" ]] || { echo "FAIL: a start that warns left no marker" >&2; exit 1; }
echo "PASS: a start that warns still prints its marker on stdout"
rm -rf "$UNITERM_UI_RECORD_DIR/markers"
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-b" record_step start --since 5)"
expect_record "the warning repeats at the next start" 0 "$status" "com.google.Chrome, pid 4023"
rm -rf "$UNITERM_UI_RECORD_DIR/markers"

status="$(RUNNER_PS_FIXTURE="$scratch/ps-no-daemon" record_step start --since 6)"
expect_record "no daemon at the start counts as a new one" 0 "$status" \
  "No testmanagerd runs now, so this run starts a new one."
rm -rf "$UNITERM_UI_RECORD_DIR/markers"

status="$(RUNNER_PS_FIXTURE="$scratch/ps-apps-quit" record_step start --since 7)"
expect_record "once the apps quit, the start passes" 0 "$status" "" "error"
expect_record_json "the start prunes the apps that no longer run" '.entries == []'
rm -rf "$UNITERM_UI_RECORD_DIR/markers"

status="$(RUNNER_LOG_FIXTURE="$scratch/record-reaches" RUNNER_PS_FIXTURE="$scratch/ps-pid-reused" \
  record_step finish --since 8 --marker "$UNITERM_UI_RECORD_DIR/markers/none.json")"
expect_record "a pid whose process started after the reach is not the app reached" 0 "$status" "" "Reopen"
expect_record_json "a reused pid is not recorded" '.entries == []'

# A record a newer checkout wrote keeps every field this one does not know. Every writer prunes, so
# the app that quit goes, and the app that still runs keeps its unknown field.
write_record() {
  mkdir -p "$UNITERM_UI_RECORD_DIR"
  printf '%s\n' "$1" >"$record_file"
}
chrome_entry="\"pid\": 4023, \"start\": $chrome_epoch, \"bundle\": \"com.google.Chrome\", \"activation_policy\": \"regular\""
write_record "{\"format\": 1, \"future\": {\"kept\": true}, \"entries\": [
  {$chrome_entry, \"daemon_pid\": 95534, \"daemon_start\": $daemon_a_epoch, \"future_field\": \"kept\"},
  {\"pid\": 5555, \"start\": 1, \"bundle\": \"com.example.Gone\", \"daemon_pid\": 95534, \"daemon_start\": 1}]}"
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 9)"
expect_record "a record with unknown fields passes under its daemon" 0 "$status" "" "error"
expect_record_json "an older writer keeps the unknown fields of the record and of each entry it keeps" \
  '.future.kept == true and (.entries | length == 1) and .entries[0].future_field == "kept"'
rm -rf "$UNITERM_UI_RECORD_DIR/markers"

write_record "{\"format\": 1, \"entries\": [{$chrome_entry, \"daemon_pid\": 95534}]}"
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 10)"
expect_record "an entry missing its daemon's start time warns" 0 "$status" "com.google.Chrome, pid 4023"
rm -rf "$UNITERM_UI_RECORD_DIR/markers"

write_record '{"format": 1, "entries": [{"bundle": "com.example.NoPid", "daemon_pid": 95534}]}'
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 11)"
expect_record "an entry missing its pid warns" 0 "$status" "com.example.NoPid, pid unknown"
rm -rf "$UNITERM_UI_RECORD_DIR/markers"

write_record '{"format": 2, "entries": []}'
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 12)"
expect_record "a record in a higher format refuses and names the file" 1 "$status" \
  "the record of reached apps, $record_file, is in format 2"
expect_record "a record in a higher format says to run from an up-to-date checkout" 1 "$status" \
  "Run the UI tests from an up-to-date checkout."

write_record '{"format": 1, "entries": [{"bundle": "com.example.Garbled", "path": "/Applications/Garbled.app", "pid": 7'
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" record_step start --since 13)"
expect_record "an unreadable record refuses and names the file" 1 "$status" \
  "the record of reached apps, $record_file, cannot be read"
expect_record "an unreadable record lists the bundle IDs a plain scan finds" 1 "$status" "    com.example.Garbled"
expect_record "an unreadable record lists the paths a plain scan finds" 1 "$status" "    /Applications/Garbled.app"
expect_record "an unreadable record says when it is safe to delete" 1 "$status" \
  "After a logout or a restart, no entry in it can match a running app"
grep -qF '"pid": 7' "$record_file" || { echo "FAIL: a refused start changed the unreadable record" >&2; exit 1; }
echo "PASS: a refused start leaves the unreadable record as it was"

# The warning says how to clear each app by its kind. launchd names an app that Launch Services opened
# application.<bundle>.<n>.<n>, and restarting that job does not reopen the app.
write_record "{\"format\": 1, \"entries\": [
  {$chrome_entry, \"daemon_pid\": 95534, \"daemon_start\": $daemon_a_epoch},
  {\"pid\": 1086, \"start\": $cc_epoch, \"bundle\": \"com.apple.controlcenter\", \"activation_policy\": \"accessory\",
   \"daemon_pid\": 95534, \"daemon_start\": $daemon_a_epoch},
  {\"pid\": 1200, \"start\": $cc_epoch, \"bundle\": \"com.apple.CharacterPaletteIM\", \"activation_policy\": \"accessory\",
   \"daemon_pid\": 95534, \"daemon_start\": $daemon_a_epoch},
  {\"pid\": 1300, \"start\": $cc_epoch, \"bundle\": \"com.example.Other\",
   \"daemon_pid\": 95534, \"daemon_start\": $daemon_a_epoch},
  {\"pid\": 1400, \"start\": $cc_epoch, \"bundle\": \"com.github.wez.wezterm\", \"path\": \"$apps/WezTerm.app\",
   \"executable\": \"$wezterm_exe\", \"daemon_pid\": 95534, \"daemon_start\": $daemon_a_epoch},
  {\"pid\": 1500, \"start\": $cc_epoch, \"bundle\": \"com.example.Menulet\", \"executable\": \"$menulet_exe\",
   \"daemon_pid\": 95534, \"daemon_start\": $daemon_a_epoch}]}"
status="$(RUNNER_PS_FIXTURE="$scratch/ps-daemon-b" record_step start --since 14)"
expect_step "the warning says to quit and reopen a regular app" "com.google.Chrome, pid 4023" \
  "To clear it, quit it and open it again."
expect_step "the warning gives the restart command for a launchd job" "com.apple.controlcenter, pid 1086" \
  "To clear it, restart it with: launchctl kickstart -k gui/$uid/com.apple.controlcenter."
expect_step "the warning says to log out for an app with no way to quit" "com.apple.CharacterPaletteIM, pid 1200" \
  "To clear it, log out and back in."
expect_step "the warning says to log out for a process of unknown kind" "com.example.Other, pid 1300" \
  "To clear it, log out and back in."

# An entry the log gave no policy, shaped like the real record's WezTerm entry of 2026-12-17. Launch
# Services opened it, so its Info.plist says what kind of app it is.
expect_step "the warning says to quit and reopen an app with no recorded policy whose Info.plist makes it regular" \
  "com.github.wez.wezterm, pid 1400" "To clear it, quit it and open it again."
expect_step "the warning says to log out for an app with no recorded policy whose Info.plist makes it an agent" \
  "com.example.Menulet, pid 1500" "To clear it, log out and back in."
rm -rf "$UNITERM_UI_RECORD_DIR/markers"

# The record has its own lock. A run queued behind one that SIGTERM ended waits for the first run's
# write, then merges with it. It does not write over it. The fixture holds the lock, writes the first
# run's entry, and releases the lock only once the queued writer said it waits.
rm -rf "$UNITERM_UI_RECORD_DIR"
mkdir -p "$UNITERM_UI_RECORD_DIR"
mkfifo "$scratch/lock-held" "$scratch/lock-release" "$scratch/lock-waiting"
cat >"$scratch/lock-hold" <<'FAKE'
#!/usr/bin/env bash
echo held >"$1"
read -r _ <"$2"
FAKE
chmod +x "$scratch/lock-hold"
lockf -k "$UNITERM_UI_RECORD_DIR/record.lock" "$scratch/lock-hold" "$scratch/lock-held" "$scratch/lock-release" &
holder_pid=$!
read -r _ <"$scratch/lock-held"

PATH="$runner_bin:$PATH" RUNNER_LOG_FIXTURE="$scratch/runner-reaches" RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" \
  python3 "$root/scripts/ui-run-record.py" finish --record "$UNITERM_UI_RECORD_DIR" --products "$reach_products" \
  --since 1 --marker "$UNITERM_UI_RECORD_DIR/markers/none.json" 2>"$scratch/lock-waiting" &
writer_pid=$!
exec 3<"$scratch/lock-waiting"
first_line=""
read -r first_line <&3 || true
if [[ "$first_line" != "Waiting for another UI run to finish writing the record of reached apps." ]]; then
  echo "FAIL: a queued writer did not wait for the record's lock: \"$first_line\"" >&2
  exit 1
fi
echo "PASS: a queued writer waits for the record's lock"

write_record "{\"format\": 1, \"entries\": [{\"pid\": 1086, \"start\": $cc_epoch, \"bundle\": \"com.apple.controlcenter\",
  \"daemon_pid\": 95534, \"daemon_start\": $daemon_a_epoch}]}"
echo release >"$scratch/lock-release"
wait "$holder_pid"
cat <&3 >/dev/null
exec 3<&-
status=0
wait "$writer_pid" || status=$?
if [[ "$status" != 0 ]]; then
  echo "FAIL: the queued writer failed with exit $status" >&2
  exit 1
fi
expect_record_json "the queued writer merges with the first run's write instead of writing over it" \
  '.entries | map(.pid) | sort == [1086, 4023]'
if compgen -G "$UNITERM_UI_RECORD_DIR/.record.json.*" >/dev/null; then
  echo "FAIL: a record write left its temporary file" >&2
  exit 1
fi
echo "PASS: each record write renames its finished file into place"

# A run whose record write fails warns, and keeps the status its tests gave it. The fake test command
# makes the record's folder read-only, so the exit trap cannot write the record.
cat >"$scratch/record-read-only" <<'FAKE'
#!/usr/bin/env bash
chmod a-w "$UNITERM_UI_RECORD_DIR"
FAKE
chmod +x "$scratch/record-read-only"
status="$(UNITERM_UI_PRODUCTS="$reach_products" RUNNER_LOG_FIXTURE="$scratch/runner-reaches" \
  RUNNER_PS_FIXTURE="$scratch/ps-daemon-a" run_runner "$scratch/record-read-only")"
chmod -R u+w "$UNITERM_UI_RECORD_DIR"
expect_runner "a passing run whose record write fails warns and passes" 0 "$status" \
  "this run's reaches could not be written to the record of reached apps"

# test-ci's runs use the scratch record. A real record at the default place, here one that cannot be
# read, neither warns them nor takes their entries. Without the scratch record, the same run warns.
fake_home="$scratch/home"
mkdir -p "$fake_home/.local/state/uniterm/ui-run-record"
printf 'not a record\n' >"$fake_home/.local/state/uniterm/ui-run-record/record.json"
status="$(HOME="$fake_home" UNITERM_UI_PRODUCTS="$reach_products" run_runner true)"
expect_runner "a real record at the default place does not touch test-ci's runs" 0 "$status" \
  "No UI test of this build ran in this window"
status=0
HOME="$fake_home" PATH="$runner_bin:$PATH" UNITERM_UI_LOCK_HELD=1 UNITERM_UI_RECORD_DIR='' \
  UNITERM_UI_LOCK_FILE="$scratch/runner.lock" UNITERM_UI_PRODUCTS="$reach_products" \
  bash "$root/scripts/run-ui-tests.sh" true >"$scratch/runner-stdout" 2>"$scratch/runner-stderr" || status=$?
expect_runner "with the folder variable cleared, as make clears it, a run reads the user's record" 0 "$status" \
  "$fake_home/.local/state/uniterm/ui-run-record/record.json, cannot be read"
expect_runner "a run whose record cannot be read goes on without it" 0 "$status" \
  "warning: this run goes on, and the apps it reaches are not recorded."
status=0
HOME="$fake_home" PATH="$runner_bin:$PATH" UNITERM_UI_LOCK_HELD=1 UNITERM_UI_RECORD_DIR='' \
  UNITERM_UI_LOCK_FILE="$scratch/runner.lock" UNITERM_UI_PRODUCTS="$reach_products" \
  bash "$root/scripts/run-ui-tests.sh" false >"$scratch/runner-stdout" 2>"$scratch/runner-stderr" || status=$?
expect_runner "a failing run whose record cannot be read still fails" 1 "$status" \
  "warning: this run goes on, and the apps it reaches are not recorded."

# A stop must end the test command with the runner. A shell holds a signal until its foreground
# command ends, so a runner that waited on its command in the foreground left the tests running after
# a CI step's timeout. This command is never released, and it leaves a child of its own behind.
cat >"$scratch/runner-family" <<'FAKE'
#!/usr/bin/env bash
sleep 300 &
echo "$$ $!" >"$1"
wait
FAKE
chmod +x "$scratch/runner-family"

# Starts the runner around the unreleased command, in the background, and waits for the command's
# pids. Arguments: any environment assignments for the runner.
start_held_runner() {
  rm -rf "$UNITERM_UI_RECORD_DIR"
  rm -f "$scratch/runner-pids"
  env PATH="$runner_bin:$PATH" UNITERM_UI_LOCK_HELD=1 UNITERM_UI_LOCK_FILE="$scratch/runner.lock" \
    UNITERM_UI_PRODUCTS="$reach_products" UNITERM_UI_RUN_GRACE=5 "$@" \
    bash "$root/scripts/run-ui-tests.sh" "$scratch/runner-family" "$scratch/runner-pids" \
    >"$scratch/runner-stdout" 2>"$scratch/runner-stderr" &
  runner_pid=$!

  local waited=0
  while [[ ! -s "$scratch/runner-pids" ]] && ((waited < 100)); do
    sleep 0.2
    waited=$((waited + 1))
  done
  read -r held_pid held_child <"$scratch/runner-pids"
}

# Waits up to 30 s for the held runner to end, and checks its status, its stderr, and that the
# command and its child are gone. A runner that is still there is killed, with its command.
expect_held_runner_ends() {
  local name="$1" want="$2" expected="$3" waited=0 status=0

  while kill -0 "$runner_pid" 2>/dev/null && ((waited < 150)); do
    sleep 0.2
    waited=$((waited + 1))
  done

  if kill -0 "$runner_pid" 2>/dev/null; then
    kill -KILL "$runner_pid" "$held_pid" "$held_child" 2>/dev/null || true
    wait "$runner_pid" 2>/dev/null || true
    echo "FAIL: $name: the runner still ran after 30 s" >&2
    cat "$scratch/runner-stderr" >&2
    exit 1
  fi

  wait "$runner_pid" || status=$?

  if [[ "$status" != "$want" ]] || ! grep -qF -- "$expected" "$scratch/runner-stderr"; then
    kill -KILL "$held_pid" "$held_child" 2>/dev/null || true
    echo "FAIL: $name: expected exit $want and \"$expected\" on stderr; got exit $status" >&2
    cat "$scratch/runner-stderr" >&2
    exit 1
  fi

  if kill -0 "$held_pid" 2>/dev/null || kill -0 "$held_child" 2>/dev/null; then
    kill -KILL "$held_pid" "$held_child" 2>/dev/null || true
    echo "FAIL: $name: the test command or its child outlived the runner" >&2
    cat "$scratch/runner-stderr" >&2
    exit 1
  fi

  echo "PASS: $name"
}

start_held_runner RUNNER_LOG_FIXTURE="$scratch/runner-reaches"
kill -TERM "$runner_pid"
expect_held_runner_ends "a runner ended by SIGTERM ends its test command and what it started" 143 \
  "com.google.Chrome, pid 4023"

# The UI test runner app is started by the system, not by the test command, so it is no child of it.
# It is told by the products folder it runs from. A copy of `sleep` there stands in for it, signed
# again as the watchdog's copy is.
sweep_products="$scratch/sweep-products"
mkdir -p "$sweep_products/Debug"
cp /bin/sleep "$sweep_products/Debug/UITests-Runner"
codesign --force --sign - "$sweep_products/Debug/UITests-Runner" 2>/dev/null
"$sweep_products/Debug/UITests-Runner" 300 &
sweep_pid=$!

start_held_runner UNITERM_UI_PRODUCTS="$sweep_products"
kill -TERM "$runner_pid"
expect_held_runner_ends "a runner that ends its run names each process of the build it ends" 143 \
  "ending process $sweep_pid, which runs from the build's products"

if kill -0 "$sweep_pid" 2>/dev/null; then
  kill -KILL "$sweep_pid" 2>/dev/null || true
  echo "FAIL: a process that runs from the build's products outlived the runner" >&2
  exit 1
fi
{
  wait "$sweep_pid" || true
} 2>/dev/null
echo "PASS: a runner that ends its run ends the processes that run from the build's products"

# The runner owns the end of a run that reaches its deadline, so a CI step's own timeout never has to.
start_held_runner UNITERM_UI_DEADLINE="$(($(date +%s) + 2))"
expect_held_runner_ends "a run that reaches its deadline is ended, and fails" 1 \
  "error: the UI test run reached its deadline"

rm -f "$scratch/runner-began"
status="$(UNITERM_UI_PRODUCTS="$reach_products" UNITERM_UI_DEADLINE="$(($(date +%s) - 1))" \
  run_runner touch "$scratch/runner-began")"
expect_runner "a run whose deadline has passed fails" 1 "$status" "error: the UI test run reached its deadline"
if [[ -e "$scratch/runner-began" ]]; then
  echo "FAIL: a run whose deadline had passed still started its test command" >&2
  exit 1
fi
echo "PASS: a run whose deadline has passed starts no test command"

status="$(UNITERM_UI_PRODUCTS="$reach_products" UNITERM_UI_DEADLINE="$(($(date +%s) + 3600))" run_runner true)"
expect_runner "a run that ends before its deadline passes" 0 "$status" ""

# A build reaches the same deadline, and is ended with what it started. A build drives nothing, so its
# mode takes no screen lock, needs no GUI session, and lists no reaches. Here the stub `swift` fails as
# it does with no session, and nothing names the build products.
build_bin="$scratch/build-bin"
mkdir -p "$build_bin"
printf '#!/usr/bin/env bash\nexit 1\n' >"$build_bin/swift"
chmod +x "$build_bin/swift"

rm -f "$scratch/runner-pids"
env -u UNITERM_UI_PRODUCTS -u UNITERM_UI_LOCK_HELD PATH="$build_bin:$PATH" \
  UNITERM_UI_LOCK_FILE="$scratch/build.lock" UNITERM_UI_RUN_GRACE=5 UNITERM_UI_DEADLINE="$(($(date +%s) + 2))" \
  bash "$root/scripts/run-ui-tests.sh" --build-only "$scratch/runner-family" "$scratch/runner-pids" \
  >"$scratch/runner-stdout" 2>"$scratch/runner-stderr" &
runner_pid=$!

waited=0
while [[ ! -s "$scratch/runner-pids" ]] && kill -0 "$runner_pid" 2>/dev/null && ((waited < 100)); do
  sleep 0.2
  waited=$((waited + 1))
done
if [[ ! -s "$scratch/runner-pids" ]]; then
  kill -KILL "$runner_pid" 2>/dev/null || true
  echo "FAIL: the runner did not start a build under its deadline" >&2
  cat "$scratch/runner-stderr" >&2
  exit 1
fi
read -r held_pid held_child <"$scratch/runner-pids"

expect_held_runner_ends "a build that reaches its deadline is ended, and fails" 1 \
  "error: the UI test build reached its deadline"

if [[ -e "$scratch/build.lock" || -e "$scratch/build.lock.holder" ]]; then
  echo "FAIL: a build took the screen lock" >&2
  exit 1
fi
echo "PASS: a build takes no screen lock"

# The command's output passes through a writer of the runner's own. A run whose output was lost must
# not pass, as it did not while the command and the writer were one pipeline.
#
# The reader of the runner's output is gone before the command writes its line.
cat >"$scratch/runner-late-line" <<'FAKE'
#!/usr/bin/env bash
sleep 1
echo "a line of output"
FAKE
chmod +x "$scratch/runner-late-line"

set +e
PATH="$runner_bin:$PATH" UNITERM_UI_LOCK_HELD=1 UNITERM_UI_LOCK_FILE="$scratch/runner.lock" \
  UNITERM_UI_PRODUCTS="$reach_products" \
  bash "$root/scripts/run-ui-tests.sh" "$scratch/runner-late-line" 2>"$scratch/runner-stderr" | true
status="${PIPESTATUS[0]}"
set -e
if [[ "$status" -eq 0 ]]; then
  echo "FAIL: a run whose output could not be written passed" >&2
  cat "$scratch/runner-stderr" >&2
  exit 1
fi
echo "PASS: a run whose output cannot be written fails"

status="$(UNITERM_UI_PRODUCTS="$reach_products" UNITERM_UI_DEADLINE=soon run_runner true)"
expect_runner "a deadline that is not a time fails the run" 64 "$status" "UNITERM_UI_DEADLINE"

# The shard's test step sets the deadline, and its own timeout must leave the runner time to end the
# run, keep the log, and list the reaches. At a tie the step's timeout would win, and leave the tests
# running.
shard_step="$(awk '/- name: Shard / { found = 1; next } found && /^      - / { exit } found' "$root/.github/workflows/ci.yml")"
shard_limit="$(sed -n 's/^        timeout-minutes: \([0-9]*\)$/\1/p' <<<"$shard_step")"
shard_deadline="$(sed -n 's/.*UNITERM_UI_DEADLINE=.*+ \([0-9]*\) \* 60.*/\1/p' <<<"$shard_step")"
if [[ -z "$shard_limit" || -z "$shard_deadline" ]] || ((shard_limit - shard_deadline < 3)); then
  echo "FAIL: the shard's deadline of \"$shard_deadline\" min is not 3 min under its step limit of \"$shard_limit\" min" >&2
  exit 1
fi
echo "PASS: the shard's deadline leaves 3 minutes of its step limit"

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

# build-ghostty.sh reads the installed Xcode and SDK before it prints a path. The fakes answer with the
# versions ghostty.pin names, so these fixtures need no Xcode, as the README promises.
fake_xcode="$scratch/fake-xcode"
mkdir -p "$fake_xcode"
(
  # shellcheck source=/dev/null
  . "$root/ghostty.pin"
  printf '#!/bin/sh\nprintf "Xcode %s\\nBuild version %s\\n"\n' "$XCODE_VERSION" "$XCODE_BUILD" >"$fake_xcode/xcodebuild"
  printf '#!/bin/sh\necho "%s"\n' "$SDK_VERSION" >"$fake_xcode/xcrun"
)
chmod +x "$fake_xcode/xcodebuild" "$fake_xcode/xcrun"

expect_cache() {
  local name="$1" want="$2"
  shift 2
  local got
  got="$(PATH="$fake_xcode:$PATH" "$@")" || {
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

# A change to the zig build options must not reuse an artifact built with the old ones.
options_copy="$scratch/ghostty-cache/options"
mkdir -p "$options_copy/scripts"
sed 's/-Dsentry=false/-Dsentry=true/' "$root/scripts/build-ghostty.sh" >"$options_copy/scripts/build-ghostty.sh"
cp "$root/ghostty.pin" "$options_copy/"
if cmp -s "$root/scripts/build-ghostty.sh" "$options_copy/scripts/build-ghostty.sh"; then
  echo "FAIL: the build options fixture changed nothing, so build-ghostty.sh no longer passes -Dsentry=false" >&2
  exit 1
fi
options_base="$(PATH="$fake_xcode:$PATH" GHOSTTY_CACHE_DIR="$scratch/elsewhere" bash "$no_git/scripts/build-ghostty.sh" path)"
options_changed="$(PATH="$fake_xcode:$PATH" GHOSTTY_CACHE_DIR="$scratch/elsewhere" bash "$options_copy/scripts/build-ghostty.sh" path)"
if [[ -z "$options_base" || "$options_base" == "$options_changed" ]]; then
  echo "FAIL: a change to the zig build options kept the artifact path $options_base" >&2
  exit 1
fi
echo "PASS: a change to the zig build options changes the Ghostty artifact key"

# The CI cache for the built library must also change with the build script that holds the options.
if ! grep -q "hashFiles('ghostty.pin', 'scripts/build-ghostty.sh'" "$root/.github/actions/macos-setup/action.yml"; then
  echo "FAIL: the setup action's Ghostty cache key does not cover scripts/build-ghostty.sh" >&2
  exit 1
fi
echo "PASS: the CI Ghostty cache key covers the build script"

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

# The clean-run counter reads commits, comparisons, runs, jobs, and logs through gh. A fake answers
# from fixture files. The entry has two tests and N 1, so three clean runs fire it.
counter="$scratch/counter"
mkdir -p "$counter"
counter_gh="$counter/gh"
cat >"$counter_gh" <<'FAKE'
#!/usr/bin/env bash
source "$FAKE_GH_GUARD"
[[ "$2" != --help ]] || fake_gh_help
is_log=0
path="${2#repos/example/repo/}"
case "$path" in
  commits\?*) file=commits.json ;;
  compare/*) file="compare-${path##*...}.json" ;;
  actions/workflows/ci.yml/runs\?*) file=runs.json ;;
  actions/workflows/nightly.yml/runs\?*) file=nightly-runs.json ;;
  actions/runs/*/attempts/*/jobs\?*)
    run="${path#actions/runs/}"
    file="jobs-${run%%/*}-$(sed -E 's|.*/attempts/([0-9]+)/.*|\1|' <<<"$path").json"
    ;;
  actions/jobs/*/logs) job="${path#actions/jobs/}"; file="log-${job%%/*}.txt"; is_log=1 ;;
  *) exit 2 ;;
esac
[[ -f "$FAKE_COUNTER/$file" ]] || exit 1
fake_gh_guard "$is_log" "$FAKE_COUNTER/$file" "${@:3}"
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

counter_job() {
  printf '{"id":%s,"name":"%s","conclusion":"failure","status":"completed","run_attempt":%s,"completed_at":"2026-12-02T00:%s:00Z"}' \
    "$1" "$2" "$3" "$4"
}

# CI names its two package jobs by shard. The entry's tests run in one, under the given id, and the
# other's log names none of them.
counter_jobs() {
  local run="$1" attempt="$2" job="$3" carried="${4:-$2}" minute="$5"
  printf '{"jobs":[%s,%s]}' "$(counter_job "$((job + 1))" "package (0)" "$carried" "$minute")" \
    "$(counter_job "$job" "package (1)" "$carried" "$minute")" >"$counter/jobs-$run-$attempt.json"
  counter_log "$((job + 1))" "BazTests testC passed"
}

# A run from before the package tests were split holds one job with no shard in its name.
counter_jobs_unsplit() {
  local run="$1" attempt="$2" job="$3" carried="${4:-$2}" minute="$5"
  printf '{"jobs":[%s]}' "$(counter_job "$job" package "$carried" "$minute")" >"$counter/jobs-$run-$attempt.json"
}

counter_log() {
  local job="$1"
  shift
  local line
  for line in "$@"; do
    printf "\033[36;1m2026-12-02T00:00:00.0Z Test Case '-[FooModule.%s]' %s.\033[0m\n" "${line% *}" "${line##* }" >>"$counter/log-$job.txt"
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
counter_jobs_unsplit 4 1 401 1 04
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
expect_counter "a log GitHub would not serve is listed" "log GitHub would not serve: run 7 attempt 1, package (1)"
FAKE_GH_FLAG=unknown expect_counter "a gh that does not know the escape flag still reads the logs" \
  "FIRED: 3 of 3 consecutive clean runs"
FAKE_GH_FLAG=nohelp expect_counter "a gh whose help query fails still reads the logs" \
  "FIRED: 3 of 3 consecutive clean runs"
grep -qF "run 1 attempt 1" "$counter/out" && {
  echo "FAIL: counter: a head without the fix was judged" >&2
  exit 1
}
grep -qF "run 7 attempt 2" "$counter/out" && {
  echo "FAIL: counter: a job a rerun carried was judged again" >&2
  exit 1
}

# The nightly run's attempts count beside the ci workflow's, under its called jobs' names.
for night in 11 12 13; do
  printf '{"jobs":[%s]}' "$(counter_job "${night}01" "full / package (1)" 1 "$night")" >"$counter/jobs-$night-1.json"
  counter_log "${night}01" "FooTests testA passed" "FooTests testB passed"
done
printf '{"workflow_runs":[%s,%s,%s]}' "$(counter_run 11 1 new)" "$(counter_run 12 1 new)" "$(counter_run 13 1 new)" \
  >"$counter/nightly-runs.json"
counter_runs "3:1:new"
expect_counter "nightly runs count toward a streak" "FIRED: 3 of 3 consecutive clean runs"
rm "$counter/nightly-runs.json"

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

# The first-try report reads a failed job's log through gh. Two failed runs on two branches each hold
# one failed job. Its log carries escape sequences, so the runs prove the report reads it and names a
# colored failing test under its own name. A name with an escape sequence in it, and a run
# conclusion with one, must reach the output with no control character.
#
# GitHub names no pull request for the commit of one that is open or was closed without merging, so
# the report matches runs to the list of pull requests. Pull request 1 was closed unmerged. Pull
# requests 2 and 3 share a branch name, one after the other. Pull request 4 comes from a fork, and 5
# from another fork under the name of 1's branch, with no run. The last run's fork is deleted.
report="$scratch/report"
mkdir -p "$report"
report_gh="$report/gh"
cat >"$report_gh" <<'FAKE'
#!/usr/bin/env bash
source "$FAKE_GH_GUARD"
[[ "$2" != --help ]] || fake_gh_help
is_log=0
path="${2#repos/example/repo/}"
case "$path" in
  actions/runs\?*page=1) file=runs.json ;;
  actions/runs\?*) file=empty-runs.json ;;
  actions/runs/*/attempts/*/jobs\?*) run="${path#actions/runs/}"; file="jobs-${run%%/*}.json" ;;
  actions/jobs/*/logs) file=log.txt; is_log=1 ;;
  commits/*/pulls) file=commit-pulls.json ;;
  pulls\?state=all*page=1) file=pulls.json ;;
  pulls/*/files\?*) file=files.json ;;
  *) exit 2 ;;
esac
[[ -f "$FAKE_REPORT/$file" ]] || exit 1
fake_gh_guard "$is_log" "$FAKE_REPORT/$file" "${@:3}"
cat "$FAKE_REPORT/$file"
FAKE
chmod +x "$report_gh"

printf '{"workflow_runs":[]}' >"$report/empty-runs.json"
printf '[]' >"$report/commit-pulls.json"
printf '[]' >"$report/files.json"

report_run() {
  local id="$1" conclusion="$2" created="$3" branch="$4" repository="$5"
  [[ "$repository" == null ]] || repository="{\"full_name\":\"$repository\"}"
  printf '{"id":%s,"name":"ci","run_attempt":1,"conclusion":"%s","created_at":"%s","head_branch":"%s","head_sha":"sha%s","head_repository":%s}' \
    "$id" "$conclusion" "$created" "$branch" "$id" "$repository"
}

report_pull() {
  local number="$1" created="$2" closed="$3" branch="$4" repository="$5"
  [[ "$closed" == null ]] || closed="\"$closed\""
  printf '{"number":%s,"created_at":"%s","closed_at":%s,"merged_at":null,"head":{"ref":"%s","repo":{"full_name":"%s"}}}' \
    "$number" "$created" "$closed" "$branch" "$repository"
}

printf '{"workflow_runs":[%s,%s,%s,%s,%s]}' \
  "$(report_run 5 success 2026-12-14T00:00:00Z subset example/repo)" \
  "$(report_run 1 failure 2026-12-10T00:00:00Z topic example/repo)" \
  "$(report_run 2 'failure\\u001b[2J' 2026-12-11T00:00:00Z other example/repo)" \
  "$(report_run 3 success 2026-12-12T00:00:00Z patch fork/repo)" \
  "$(report_run 4 success 2026-12-13T00:00:00Z gone null)" \
  >"$report/runs.json"
printf '[%s,%s,%s,%s,%s]' \
  "$(report_pull 1 2026-12-09T00:00:00Z 2026-12-15T00:00:00Z topic example/repo)" \
  "$(report_pull 2 2026-12-02T00:00:00Z 2026-12-03T00:00:00Z other example/repo)" \
  "$(report_pull 3 2026-12-10T12:00:00Z null other example/repo)" \
  "$(report_pull 4 2026-12-11T12:00:00Z null patch fork/repo)" \
  "$(report_pull 5 2026-12-09T00:00:00Z null topic stranger/repo)" \
  >"$report/pulls.json"
printf '{"jobs":[{"id":11,"name":"app (0)","conclusion":"failure","started_at":"2026-12-10T00:00:00Z","completed_at":"2026-12-10T00:12:00Z","labels":["macos-26"]}]}' \
  >"$report/jobs-1.json"
sed 's/"id":11/"id":21/' "$report/jobs-1.json" >"$report/jobs-2.json"
sed 's/"id":11/"id":31/; s/"failure"/"success"/' "$report/jobs-1.json" >"$report/jobs-3.json"
sed 's/"id":11/"id":41/; s/"failure"/"success"/' "$report/jobs-1.json" >"$report/jobs-4.json"
sed 's/"id":11/"id":51/; s/"failure"/"success"/; s/app (0)/app (0, subset)/' "$report/jobs-1.json" >"$report/jobs-5.json"
printf "\033[36;1m2026-12-10T00:05:00.0Z Test Case '-[FooModule.FooTests testA]' failed (1.000 seconds).\033[0m\n" >"$report/log.txt"
printf "2026-12-10T00:05:01.0Z Test Case '-[FooModule.BarTests ev\033[2Jil]' failed (1.000 seconds).\n" >>"$report/log.txt"

expect_report() {
  local name="$1"
  FAKE_REPORT="$report" python3 "$root/scripts/ci-first-try-report.py" --gh "$report_gh" --repo example/repo \
    --cache "$scratch/report-cache-$RANDOM" --since 2026-12-01T00:00:00Z --until 2026-12-20T00:00:00Z \
    >"$report/out" 2>&1 || {
    echo "FAIL: report: $name: it exited with an error" >&2
    cat "$report/out" >&2
    exit 1
  }

  local expected
  for expected in "Failed jobs: 2, of which 0 have a log GitHub no longer serves" "Distinct failing tests: 2" \
    "FooTests/testA" "BarTests/ev" "by the target graph, over 3 pull requests:" \
    "pull request runs that match no pull request: 1" "Pull request runs that ran the test jobs: 4" \
    "left out, since they ran a subset of the tests: 1"; do
    if ! grep -qF -- "$expected" "$report/out"; then
      echo "FAIL: report: $name: expected \"$expected\"" >&2
      cat "$report/out" >&2
      exit 1
    fi
  done
  if LC_ALL=C grep -q $'[\001-\010\013-\037\177]' "$report/out"; then
    echo "FAIL: report: $name: the output holds a control character" >&2
    cat -v "$report/out" >&2
    exit 1
  fi
  echo "PASS: report: $name"
}

expect_report "a failed job's log holding an escape sequence is read"
FAKE_GH_FLAG=unknown expect_report "a gh that does not know the escape flag still reads the logs"
FAKE_GH_FLAG=nohelp expect_report "a gh whose help query fails still reads the logs"

# The class times and the flaky-test counts read the jobs' names. A run of a subset names only the
# classes a change reached, and a shared job runs package tests under an app job's name.
times_bin="$scratch/times-bin"
mkdir -p "$times_bin"
cat >"$times_bin/gh" <<'FAKE'
#!/usr/bin/env bash
if [[ "$1" == api ]]; then
  printf '{"jobs":[{"id":1,"name":"%s","conclusion":"success"}]}' "$FAKE_JOB"
else
  printf "Test Suite 'FooUITests' passed at 2026-12-01.\n Executed 1 test, with 0 failures in 2.5 (2.6) seconds\n"
fi
FAKE
chmod +x "$times_bin/gh"
if ! PATH="$times_bin:$PATH" FAKE_JOB="app (0)" "$root/scripts/ui-test-class-times.py" 1 >"$scratch/log" 2>&1 ||
  ! grep -qx "FooUITests 2.5" "$scratch/log"; then
  echo "FAIL: the class times do not read a full run" >&2
  cat "$scratch/log" >&2
  exit 1
fi
echo "PASS: the class times read a full run"
if ! PATH="$times_bin:$PATH" FAKE_JOB="full / app (0)" "$root/scripts/ui-test-class-times.py" 1 >"$scratch/log" 2>&1 ||
  ! grep -qx "FooUITests 2.5" "$scratch/log"; then
  echo "FAIL: the class times do not read a nightly run" >&2
  cat "$scratch/log" >&2
  exit 1
fi
echo "PASS: the class times read a nightly run"
if PATH="$times_bin:$PATH" FAKE_JOB="app (0, subset)" "$root/scripts/ui-test-class-times.py" 1 >"$scratch/log" 2>&1 ||
  ! grep -qF "ran a subset" "$scratch/log"; then
  echo "FAIL: the class times read a run of a subset" >&2
  cat "$scratch/log" >&2
  exit 1
fi
echo "PASS: the class times refuse a run of a subset"

if ! python3 -B - "$root/scripts/flaky-clean-runs.py" <<'PY'; then
import importlib.util, sys
spec = importlib.util.spec_from_file_location("flaky", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules["flaky"] = module
spec.loader.exec_module(module)
package, ui = [("FooTests", "testA")], [("FooUITests", "testA")]
for name, tests, expected in (
    ("package (0)", package, True), ("full / package (0)", package, True), ("app (0, package, subset)", package, True),
    ("app (0)", package, False), ("full / app (1)", ui, True), ("package (0)", ui, False),
):
    assert module.wants({"name": name}, tests) == expected, (name, tests)
PY
  echo "FAIL: the flaky-test counts read the wrong jobs" >&2
  exit 1
fi
echo "PASS: the flaky-test counts read shared and nightly jobs"

# The signature report must say so when a Mac's WebKit differs from the table. This copy of the script
# expects another signature for one method, and names a method and a class WebKit does not have. The
# report must give the signature this Mac has, so the table can be corrected from the output alone.
sed -e 's|^WKWebView _inspector @16@0:8$|WKWebView _inspector v16@0:8|' \
  -e 's|^_WKInspector webView @16@0:8$|_WKInspector webViewThatIsGone @16@0:8|' \
  -e 's|^_WKResourceLoadInfo$|_WKClassThatIsGone|' \
  "$root/scripts/private-webkit-signatures.sh" >"$scratch/signatures-drifted.sh"
status=0
bash "$scratch/signatures-drifted.sh" >"$scratch/signatures-out" 2>&1 || status=$?
if [[ "$status" != 1 ]] ||
  ! grep -qxF 'changed  WKWebView _inspector v16@0:8 now @16@0:8' "$scratch/signatures-out" ||
  ! grep -qxF 'missing  _WKInspector webViewThatIsGone @16@0:8' "$scratch/signatures-out" ||
  ! grep -qxF 'missing  class _WKClassThatIsGone' "$scratch/signatures-out" ||
  ! grep -qxF 'result: 3 changed or missing' "$scratch/signatures-out" ||
  ! grep -qE '^macOS: [0-9.]+ \([0-9A-Za-z]+\)$' "$scratch/signatures-out" ||
  ! grep -qE '^WebKit: [0-9.]+ \([0-9.]+\)$' "$scratch/signatures-out"; then
  echo "FAIL: the signature report missed a changed method, a missing one, or a version line; exit $status" >&2
  cat "$scratch/signatures-out" >&2
  exit 1
fi
echo "PASS: the signature report names a changed method with the signature this Mac has, and what is missing"

# Setup installs Tart with Homebrew on a Mac that has none. Homebrew trusts only the formula a command
# names, and Tart depends on softnet from the same tap. This fake brew refuses the install until softnet
# is trusted, as Homebrew does, and the fake tart it installs says the VM is already here.
#
# Homebrew also refuses Tart on a Mac whose Xcode is older than it accepts, which the pinned Xcode can
# be. Setup then installs the release that tart.pin names. The fake release here is a local archive.
if [[ "$(uname -m)" != arm64 ]]; then
  echo "SKIP: VM setup runs only on Apple silicon"
  exit 0
fi

setup_bin="$scratch/setup-bin"
mkdir -p "$setup_bin"
cat >"$setup_bin/brew" <<'EOF'
#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
case "$1" in
  help) exit 0 ;;
  trust) echo "$3" >>"$here/trusted" ;;
  install)
    if [[ -n "${FAKE_BREW_BROKEN:-}" ]]; then
      echo "Error: Your Xcode (26.6) at /Applications/Xcode.app is too outdated." >&2
      exit 1
    fi
    if ! grep -qxF openai/tools/softnet "$here/trusted" 2>/dev/null; then
      echo "Error: Refusing to load formula openai/tools/softnet from untrusted tap openai/tools." >&2
      exit 1
    fi
    printf '#!/bin/bash\nexit 0\n' >"$here/tart"
    chmod +x "$here/tart"
    ;;
esac
EOF
chmod +x "$setup_bin/brew"

mkdir -p "$scratch/setup-release/tart.app/Contents/MacOS"
printf '#!/bin/bash\nexit 0\n' >"$scratch/setup-release/tart.app/Contents/MacOS/tart"
chmod +x "$scratch/setup-release/tart.app/Contents/MacOS/tart"
tar -czf "$scratch/setup-release.tar.gz" -C "$scratch/setup-release" tart.app
setup_sha="$(shasum -a 256 "$scratch/setup-release.tar.gz" | awk '{ print $1 }')"

write_tart_pin() {
  printf 'TART_VERSION=9.9.9\nTART_URL=file://%s\nTART_SHA256=%s\n' "$scratch/setup-release.tar.gz" "$1" >"$scratch/setup-tart.pin"
}

run_setup() {
  rm -rf "$scratch/setup-choice" "$scratch/setup-tart"
  status=0
  PATH="$setup_bin:/usr/bin:/bin" UNITERM_HOMEBREW_BIN="$setup_bin" \
    UNITERM_TART_PIN="$scratch/setup-tart.pin" UNITERM_TART_DIR="$scratch/setup-tart" \
    UNITERM_UI_RUNNER_FILE="$scratch/setup-choice" UNITERM_UI_VM_LIST="$scratch/setup-vms" \
    bash "$root/scripts/ui-test-setup.sh" vm >"$scratch/setup-out" 2>&1 </dev/null || status=$?
}

write_tart_pin 0000000000000000000000000000000000000000000000000000000000000000
FAKE_BREW_BROKEN=1 run_setup
if [[ "$status" != 1 ]] || [[ -e "$scratch/setup-choice" ]] || [[ -e "$scratch/setup-tart/bin/tart" ]] ||
  ! grep -qF "but tart.pin expects" "$scratch/setup-out"; then
  echo "FAIL: setup installed a Tart release that tart.pin does not name, or did not say why it stopped; exit $status" >&2
  cat "$scratch/setup-out" >&2
  exit 1
fi
echo "PASS: setup refuses a Tart release whose hash is not the pinned one, and saves no choice"

write_tart_pin "$setup_sha"
FAKE_BREW_BROKEN=1 run_setup
if [[ "$status" != 0 ]] || [[ "$(cat "$scratch/setup-choice" 2>/dev/null)" != vm ]] ||
  [[ ! -x "$scratch/setup-tart/bin/tart" ]] || ! "$scratch/setup-tart/bin/tart" get anything; then
  echo "FAIL: setup did not install the pinned Tart release when Homebrew refused; exit $status" >&2
  cat "$scratch/setup-out" >&2
  exit 1
fi
echo "PASS: setup installs the pinned Tart release when Homebrew refuses, and saves the choice"

run_setup
if [[ "$status" != 0 ]] || [[ "$(cat "$scratch/setup-choice" 2>/dev/null)" != vm ]] ||
  [[ -e "$scratch/setup-tart/bin/tart" ]]; then
  echo "FAIL: setup did not install Tart past Homebrew's tap trust; exit $status" >&2
  cat "$scratch/setup-out" >&2
  exit 1
fi
echo "PASS: setup trusts Tart's dependency before it installs Tart with Homebrew, and saves the choice"
