SHELL := bash -o pipefail
.DEFAULT_GOAL := help
.DELETE_ON_ERROR:
.SUFFIXES:
MAKEFLAGS += --warn-undefined-variables

# The recipes and the repo's scripts run the first bash on PATH. The system bash 3.2 corrupted its
# own heap under check-resolved-directory.sh and died with a bus error, so make refuses it here
# rather than fail at random later.
#
# The targets below only hand over to a script the system bash can run, so a machine that runs its UI
# tests in a VM needs no newer bash. A direct run goes through a second make, which checks.
ui_handover_goals := test-app test-app-select test-app-shard ci-app ui-test-setup test-changed \
	test-package-changed test-app-changed
BASH_MAJOR := $(shell bash -c 'echo $${BASH_VERSINFO[0]}')
ifneq ($(if $(MAKECMDGOALS),$(filter-out $(ui_handover_goals),$(MAKECMDGOALS)),help),)
ifneq ($(filter 0 1 2 3,$(BASH_MAJOR)),)
$(error The first bash on PATH is version $(BASH_MAJOR), and the scripts need bash 4 or later. Install one with `brew install bash`, and put its bin directory ahead of /bin on PATH)
endif
endif

# Everything the build writes stays under the repo, so a sandboxed shell can run it.

# Xcode build output, including the .app bundle.
DERIVED_DATA ?= .build/DerivedData
# Xcode build output for the UI tests. A test build signs the helpers with Xcode's test exceptions,
# and a later plain build in the same folder keeps the app's copies of them. So the UI tests build
# here, apart from the app that `make run` launches and the helper sandbox tests probe.
TEST_DERIVED_DATA ?= .build/DerivedData-test
# Where SwiftPM keeps checkouts for the Xcode build.
SOURCE_PACKAGES ?= .build/SourcePackages
# Where `swift build` and `swift test` keep the package build.
SWIFTPM_SCRATCH ?= .build/swiftpm
# Set by CI to the repository cache prepared for this run.
SWIFTPM_PREPARED_CACHE ?=
# Xcode build configuration.
CONFIGURATION ?= Debug
# Where `make fuzz` keeps its address-sanitized package build, apart from the ordinary one.
FUZZ_SCRATCH ?= .build/swiftpm-fuzz
# Where `make map-cost` keeps its optimized package build.
MAP_COST_SCRATCH ?= .build/swiftpm-release
# Where `make canvas-layout-cost` keeps its build, which optimizes the C as well as the Swift.
CANVAS_LAYOUT_COST_SCRATCH ?= .build/swiftpm-release-c
# How many mutated inputs each fuzz test of `make fuzz` tries. `make test-package` runs the same
# fuzzers at a small count.
FUZZ_ITERATIONS ?= 5000
# Space-separated Swift paths, relative to the repo root, for fmt-select. Empty formats nothing.
FILES ?=
# Set to 1 to have clean-test-processes list what it would end, without ending it, or to have the
# test-changed targets print their plan and run nothing.
DRY_RUN ?=
# A git ref that widens the test-changed targets to every change since its merge base with HEAD. Empty
# covers only the uncommitted and untracked files.
BASE ?=
# Set to 1 to let test-changed or test-app-changed run the full UI suite when their plan holds it.
FULL_UI ?=
# Seconds one package test may run before it is sampled and aborted. It sits above the longest wait
# a failing test makes, so a failing test still reports its own assertion.
TEST_TIME_LIMIT ?= 120
# Where a package test that runs past TEST_TIME_LIMIT leaves its evidence. The newest ten files stay.
TEST_HANG_DIR ?= .build/test-hangs
# Where the UI tests run, vm or host. Empty uses the choice ui-test-setup saved on this machine.
UI_TEST_RUNNER ?=
# Set to 1 to let ui-test-setup download a VM image without a terminal to ask in.
UI_TEST_VM_DOWNLOAD ?=
# The Xcode archive ui-test-setup installs in a new VM. Empty looks in ~/Downloads and /Users/Shared.
UI_TEST_XIP ?=
# How many VMs UI tests may use at once, 1 or 2, for ui-test-setup. Empty keeps the saved list.
UI_TEST_VMS ?=
# Space-separated UI test classes or Class/testMethod names, for test-app-select.
UI_TESTS ?=
# Expected test count for test-app-select. When set, the target fails if the bundle's started-test
# count differs. When empty, only zero tests fail.
EXPECTED_TESTS ?=
# 0-based shard index for test-app-shard, from 0 to SHARDS-1, and for test-package-shard and
# ci-package-job, 0 or 1.
SHARD ?=
# Total number of shards for test-app-shard. Must be at least 1.
SHARDS ?=
# Space-separated UI test classes that test-app-shard splits. Empty splits every class in the bundle,
# and a name the bundle lacks fails.
UI_CLASSES ?=
# Space-separated package test targets, for test-package-planned.
PACKAGE_TARGETS ?=
# What ci-package-job runs as its tests: shard, planned, or empty for none.
TESTS ?=
# Space-separated targets that ci-package-job runs before and after its tests.
CHECKS_BEFORE ?=
CHECKS_AFTER ?=
# The targets test-planned-here runs for the package and UI tests.
PACKAGE_STEP ?=
UI_STEP ?=
# Space-separated swift test filters, for test-package-select. Each is a regular expression, and
# reaches swift test as typed.
PACKAGE_TESTS ?=

# Quotes $(1) as one shell word. The select targets read their names with $(value ...), so make leaves
# a `$` alone, and this quote leaves a `|`, a glob, or a backtick alone too.
shell_quote = '$(subst ','\'',$(1))'

# Start of the window ci-first-try-report measures, in UTC, such as 2026-12-05T19:08:00Z.
SINCE ?=
# End of that window, in UTC. Empty means now.
UNTIL ?=
# The compatibility record that test-webkit-smoke writes this build's entry into.
WEBKIT_RECORD ?= $(abspath Packages/UnitermKit/Sources/BrowserInspector/Resources/webkit-compatibility.json)

PACKAGE_DIR := Packages/UnitermKit
empty :=
space := $(empty) $(empty)
SWIFT_DIRS := App Helpers UITestFixtures UITests $(PACKAGE_DIR)/Sources $(PACKAGE_DIR)/Tests $(PACKAGE_DIR)/Package.swift
swiftpm_ci_flags = $(if $(SWIFTPM_PREPARED_CACHE),--cache-path "$(abspath $(SWIFTPM_PREPARED_CACHE))" --only-use-versions-from-resolved-file)
xcode_swiftpm_ci_flags = $(if $(SWIFTPM_PREPARED_CACHE),-packageCachePath "$(abspath $(SWIFTPM_PREPARED_CACHE))" -scmProvider system -onlyUsePackageVersionsFromResolvedFile)
# The fixtures of test-ci hang on purpose, so only the targets that run real tests name the folder.
keep_test_hangs = RUN_SWIFT_TESTS_KEEP="$(abspath $(TEST_HANG_DIR))"
xcodebuild_into = xcodebuild -project uniterm.xcodeproj -scheme uniterm \
	-configuration $(CONFIGURATION) \
	-derivedDataPath $(1) \
	-clonedSourcePackagesDirPath $(SOURCE_PACKAGES) $(xcode_swiftpm_ci_flags)
XCODEBUILD := $(call xcodebuild_into,$(DERIVED_DATA))
XCODEBUILD_TEST := $(call xcodebuild_into,$(TEST_DERIVED_DATA))
# Goes ahead of every Xcode build, so none reuses a GhosttyKit module compiled from another header.
drop_modules = scripts/drop-ghosttykit-modules.sh "$(DERIVED_DATA)"
drop_test_modules = scripts/drop-ghosttykit-modules.sh "$(TEST_DERIVED_DATA)"
# The UI test build's products. A process a UI run reaches counts as the build's own only under here.
ui_products = UNITERM_UI_PRODUCTS="$(abspath $(TEST_DERIVED_DATA))/Build/Products"
#
# Each UI recipe clears UNITERM_UI_RECORD_DIR as literal text, not through a variable, so nothing set in the
# environment or on the command line moves a run off the user's record of reached apps and past its stop. Only
# test-ci's fixtures, which call the runner directly, point it at a scratch folder.

UI_TEST_FLAGS := -test-timeouts-enabled YES \
	-default-test-execution-time-allowance 60 -maximum-test-execution-time-allowance 120 \
	-collect-test-diagnostics never
# The Xcode target's name holds a space, so each -only-testing argument is quoted whole.
UI_TEST_TARGET := uniterm UITests

##@ Build

.PHONY: help
help: ## Show this help
	@awk 'BEGIN { FS = ":.*## " } \
		/^##@ / { printf "\n%s\n", substr($$0, 5) } \
		/^[a-zA-Z0-9_.\/-]+:([^=]|$$).*## / { printf "  %-24s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

.PHONY: ghostty
ghostty: ## Build the pinned GhosttyKit and link it into the package (needs Zig, only on a cold cache)
	scripts/build-ghostty.sh

.PHONY: build
build: check-ghosttykit-imports check-private-webkit check-janet-isolation check-resolved-directory ghostty ## Build uniterm.app
	$(drop_modules)
	$(XCODEBUILD) build

# Runs the binary in the foreground, not through `open`, so the shell owns the process and sees its logs
# and any crash. The app uses the real settings and saves its layout to Application Support.
.PHONY: run
run: build ## Build, then run uniterm.app in the foreground
	$(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/MacOS/uniterm

.PHONY: clean
clean: ## Remove Xcode and SwiftPM build output. Keeps the Ghostty cache
	rm -rf .build/DerivedData .build/DerivedData-test .build/SourcePackages .build/swiftpm

# A hung package test outlives a cancelled `swift test`, and only this checkout's orphans are ended.
.PHONY: clean-test-processes
clean-test-processes: ## End xctest processes orphaned by a hung or cancelled test run, e.g. make clean-test-processes DRY_RUN=1
	scripts/clean-test-processes.sh $(if $(DRY_RUN),--dry-run) "$(abspath $(SWIFTPM_SCRATCH))" "$(abspath $(FUZZ_SCRATCH))"

##@ Test

.PHONY: test-ci
test-ci: ## Verify CI change detection, result gating, the package test time limit, the app job's step-limit budget, and the waiting-evidence report with fixtures
	bash scripts/test-ci.sh

.PHONY: test
test: test-ci test-package test-helper-sandbox test-app ## Run CI gating, package tests, helper sandbox tests, and app UI tests

# The log store tests run in a test process of their own. A full run's web views log enough that
# the unified log quarantines the main test process, and a quarantined process reads nothing back.
.PHONY: test-package
test-package: ghostty ## Run the package tests with swift test, each test under TEST_TIME_LIMIT seconds, then the log store tests in a process of their own. A test past the limit keeps its evidence in .build/test-hangs
	cd $(PACKAGE_DIR) && $(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
		swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(swiftpm_ci_flags) --skip LogStoreTests --skip BrowserInspectorSmokeTests
	cd $(PACKAGE_DIR) && $(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
		swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(swiftpm_ci_flags) --filter LogStoreTests

# CI runs the package tests as two jobs on two runners, split by test target. Half 0 runs the targets
# this pattern names. Half 1 skips the same pattern, so it runs every other target, including any
# target added later. The split weighs the targets by run 48735698981's serial test times: the four
# targets here took 14.6 minutes, and the rest 20.4. In a full CI run, half 0's job also takes the
# macOS checks. Half 1 runs the log store tests in a process of their own, the same way test-package does.
package_shard_0_targets := ^(BrowserAppletTests|BrowserInspectorTests|ExecDriverTests|TerminalSurfaceTests)\.

.PHONY: test-package-shard
test-package-shard: ghostty ## Run one half of the package tests, e.g. make test-package-shard SHARD=0. Together the two halves run what test-package runs
	if [[ "$(SHARD)" != 0 && "$(SHARD)" != 1 ]]; then echo "Error: SHARD must be 0 or 1" >&2; exit 1; fi
	if [[ "$(SHARD)" == 0 ]]; then \
		cd $(PACKAGE_DIR) && $(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
			swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(swiftpm_ci_flags) --filter '$(package_shard_0_targets)' --skip LogStoreTests --skip BrowserInspectorSmokeTests; \
	else \
		cd $(PACKAGE_DIR) && $(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
			swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(swiftpm_ci_flags) --skip '$(package_shard_0_targets)' --skip LogStoreTests --skip BrowserInspectorSmokeTests && \
		$(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
			swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(swiftpm_ci_flags) --filter LogStoreTests; \
	fi

# An empty list fails instead of falling back to the whole suite, so a partial run never passes for
# a full one.
.PHONY: test-package-select
test-package-select: ghostty ## Run only the named package tests, e.g. make test-package-select PACKAGE_TESTS='LayoutStoreTests'
	$(if $(strip $(value PACKAGE_TESTS)),,$(error PACKAGE_TESTS is empty. Name the tests to run, or use make test-package for all of them))
	cd $(PACKAGE_DIR) && $(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
		swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(foreach t,$(value PACKAGE_TESTS),--filter $(call shell_quote,$(t)))

# The smoke tests drive real web views against the private WebKit module, and the run records which
# capabilities passed on this macOS build in the compatibility record the app ships. A capability is
# on when any recorded build passes it, so no run is owed on other builds, and a change to the
# module's sources makes no entry stale. Run it when a capability or its smoke driver changes. A run
# in a sandbox cannot start WebKit.
.PHONY: test-webkit-smoke
test-webkit-smoke: ghostty ## Run the WebKit smoke tests against real web views and rewrite this build's entry in the compatibility record (commit the result)
	cd $(PACKAGE_DIR) && UNITERM_WEBKIT_RECORD="$(WEBKIT_RECORD)" $(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
		swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(swiftpm_ci_flags) --filter BrowserInspectorSmokeTests

# The targets that CI's subsets name. It is the package tests' second split: the plan picks whole test
# targets, and they run as test-package runs them.
planned_filter = ^($(subst $(space),|,$(strip $(PACKAGE_TARGETS))))\.

# The named targets that hold log store classes, and the filter that takes those classes alone.
log_store_targets = $(sort $(foreach found,$(shell find $(addprefix $(PACKAGE_DIR)/Tests/,$(PACKAGE_TARGETS)) -name '*LogStoreTests.swift' 2>/dev/null),$(firstword $(subst /, ,$(found:$(PACKAGE_DIR)/Tests/%=%)))))
log_store_filter = ^($(subst $(space),|,$(log_store_targets)))\..*LogStoreTests

.PHONY: test-package-planned
test-package-planned: ghostty ## Run the named package test targets as CI runs them, e.g. make test-package-planned PACKAGE_TARGETS='AtomicFileTests ThemeTests'
	$(if $(strip $(PACKAGE_TARGETS)),,$(error PACKAGE_TARGETS is empty. Name the test targets to run, or use make test-package for all of them))
	cd $(PACKAGE_DIR) && $(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
		swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(swiftpm_ci_flags) --filter '$(planned_filter)' --skip LogStoreTests --skip BrowserInspectorSmokeTests
	if [[ -n "$(log_store_targets)" ]]; then \
		cd $(PACKAGE_DIR) && $(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
			swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(swiftpm_ci_flags) --filter '$(log_store_filter)'; \
	else \
		echo "No log store tests in the selected targets."; \
	fi

# A helper's sandbox cannot be proved from a package build. This runs the probe and the samples
# against each helper inside the built app, and it fails when a helper is missing, so a lost copy
# phase cannot pass quietly. It also checks that the pane command folder holds only the ghostty stub
# and the uniterm link, and that the app's signature verifies with the link in place.
#
# Run it outside an agent sandbox, where the helpers can start.
.PHONY: test-helper-sandbox
test-helper-sandbox: build ## Run each helper's sandbox probe and samples, the list converter's and the lookup helper's included, the sandbox-off check, the command's hardened runtime check, and the pane command folder's check, against the built app
	scripts/check-pane-command-folder.sh "$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app"
	test -x "$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/ImageDecoder"
	test -x "$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/DocumentDecoder"
	test -x "$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/ListConverter"
	test -x "$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/uniterm"
	test -x "$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/ChildGuard"
	test -x "$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/LookupHelper"
	scripts/check-sandbox-off.sh "$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app"
	cd $(PACKAGE_DIR) && \
		UNITERM_IMAGE_HELPER="$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/ImageDecoder" \
		UNITERM_DOCUMENT_HELPER="$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/DocumentDecoder" \
		UNITERM_LIST_HELPER="$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/ListConverter" \
		UNITERM_COMMAND_HELPER="$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/uniterm" \
		UNITERM_LOOKUP_HELPER="$(abspath $(DERIVED_DATA))/Build/Products/$(CONFIGURATION)/uniterm.app/Contents/Helpers/LookupHelper" \
		$(keep_test_hangs) ../../scripts/run-swift-tests.sh $(TEST_TIME_LIMIT) \
		swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(swiftpm_ci_flags) --filter HelperSandboxTests

.PHONY: fuzz
fuzz: ghostty ## Fuzz the table, GeoJSON reader, GeoJSON patcher, wire, list wire, exec frame, lookup wire, controller, policy, declaration, form spec, and PDF readers under ASan. Slow, so make ci skips it
	cd $(PACKAGE_DIR) && UNITERM_FUZZ_ITERATIONS=$(FUZZ_ITERATIONS) \
		swift test --sanitize=address --scratch-path ../../$(FUZZ_SCRATCH) \
		--filter TableFuzzTests --filter GeoJSONFuzzTests --filter GeoJSONPatcherFuzzTests --filter ImageWireFuzzTests \
		--filter DocumentWireFuzzTests --filter PDFFuzzTests --filter ScriptWireFuzzTests \
		--filter ExecFrameFuzzTests --filter ControllerFormatFuzzTests --filter ControllerPolicyFuzzTests \
		--filter DeclaredScriptFuzzTests --filter FormSpecFuzzTests --filter ListWireFuzzTests --filter LookupWireFuzzTests

# An unoptimized build patches a map document about 40 times slower than an optimized one, so the map's
# byte bound rests on this run. It builds the package tests with -O, since the test fixtures need the
# debug configuration. It prints the decoder's cost and the main-thread gap of one edit of each
# kind through the applet, at each size in MAP_COST_MIB.
MAP_COST_MIB ?= 1,4,8,16,20,24,28,32
.PHONY: map-cost
map-cost: ghostty ## Measure the map's decoder and edit costs in an optimized build. Prints numbers and asserts almost nothing
	cd $(PACKAGE_DIR) && UNITERM_MAP_COST=1 UNITERM_MAP_COST_MIB=$(MAP_COST_MIB) \
		swift test -Xswiftc -O --scratch-path ../../$(MAP_COST_SCRATCH) \
		--filter MapEditCostTests

# A PDF page is drawn by a helper that maps the file, so the time to show a page of a large file rests
# on this run. It makes a 100-page PDF of at least 50 MB, then prints the time from the show-markdown
# call to the page's bitmap loading, for pages 1, 50, and 100. It builds the package tests with -O,
# so the helper is optimized too.
.PHONY: page-draw-cost
page-draw-cost: ghostty ## Measure the time to show a page of a large PDF in an optimized build. Prints numbers, asserts every page loads
	cd $(PACKAGE_DIR) && UNITERM_PAGE_DRAW_COST=1 \
		swift test -Xswiftc -O --scratch-path ../../$(MAP_COST_SCRATCH) \
		--filter PageDrawCostTests

# The palette ranks tabs on a worker, and the main thread sends and applies. This builds one browser
# pane of 1,000 and then 10,000 tabs in a window, with the palette's wake injected and the worker
# stepped. It prints the main thread's send and apply for a rebuild, a keystroke, and a background
# change, the worker's time for each, and a report, each as min/median/max over seven samples. It
# also prints the derived main-thread cost per second of a title change. It builds the package tests
# with -O. Each run is one process, so run it again for more samples.
.PHONY: palette-cost
palette-cost: ghostty ## Measure the palette's main-thread send and apply, the worker's time, and the applet's report at 1,000 and 10,000 tabs in an optimized build. Prints numbers, asserts counts
	cd $(PACKAGE_DIR) && UNITERM_PALETTE_COST=1 \
		swift test -Xswiftc -O --scratch-path ../../$(MAP_COST_SCRATCH) \
		--filter PaletteCostTests

# Each row of a listing crosses a socket from a lookup helper, so a large folder's cost rests on this
# run. It builds folders of 50,000 files, of 45,000 files with 5,000 folders, of 1,000 links, and of
# 20 files, and prints the time to the first rows, to the end of the listing, and to every link's
# kind, with the longest main-thread gap, each as min/median/max over seven runs. It builds the
# package tests with -O, so the helper is optimized too.
.PHONY: folder-listing-cost
folder-listing-cost: ghostty ## Measure the time to list large folders in an optimized build. Prints numbers, asserts counts
	cd $(PACKAGE_DIR) && UNITERM_FOLDER_LISTING_COST=1 \
		swift test -Xswiftc -O --scratch-path ../../$(MAP_COST_SCRATCH) \
		--filter FolderListingCostTests

# The diagram module's layered layout runs in a script's Janet VM. This lays out a 200-node, 300-edge
# graph in the shim against a stand-in canvas, and prints min/median/max over five runs of the wall
# time, the script's own time, and the peak bytes the VM held, beside the same graph drawn with no
# layout and an empty run. -Xswiftc -O leaves C at -O0, so it adds -Xcc -O2 for the vendored Janet,
# in a scratch path of its own so the other cost targets keep their builds. It prints whether the C
# was optimized, and asserts counts only.
.PHONY: canvas-layout-cost
canvas-layout-cost: ghostty ## Measure the diagram module's layered layout of 200 nodes and 300 edges in a build that optimizes Swift and C. Prints numbers, asserts counts
	cd $(PACKAGE_DIR) && UNITERM_CANVAS_LAYOUT_COST=1 \
		swift test -Xswiftc -O -Xcc -O2 --scratch-path ../../$(CANVAS_LAYOUT_COST_SCRATCH) \
		--filter CanvasLayoutCostTests

# The data viewer's ceiling counts the bytes its leases were charged, and the process holds more than
# that for the same rows. This loads a synthetic CSV at each size in DATA_FOOTPRINT_MIB and prints the
# charged bytes, the footprint the load added, and their ratio. It builds the package tests with -O.
# It asserts the row count and the end of the load, and nothing about the numbers.
DATA_FOOTPRINT_MIB ?= 8,32,128,512
.PHONY: data-footprint
data-footprint: ghostty ## Measure the process footprint of loaded data files against the bytes their leases were charged, in an optimized build. Prints numbers, asserts counts
	cd $(PACKAGE_DIR) && UNITERM_DATA_FOOTPRINT=1 UNITERM_DATA_FOOTPRINT_MIB=$(DATA_FOOTPRINT_MIB) \
		swift test -Xswiftc -O --scratch-path ../../$(MAP_COST_SCRATCH) \
		--filter DataFootprintTests

.PHONY: ui-test-setup
ui-test-setup: ## Choose where this machine runs the UI tests, in a VM or directly, and set that up, e.g. make ui-test-setup UI_TEST_RUNNER=vm. With no choice named, it asks. UI_TEST_VMS=2 adds a second VM, so two runs can go at once
	UI_TEST_VM_DOWNLOAD="$(UI_TEST_VM_DOWNLOAD)" UI_TEST_XIP="$(UI_TEST_XIP)" UI_TEST_VMS="$(UI_TEST_VMS)" scripts/ui-test-setup.sh $(UI_TEST_RUNNER)

# The three UI targets hand over to their -here twins, in the VM or on this machine. The runner script
# calls make by name, since a literal $(MAKE) in these recipes would start a run under make -n.
ui_runner = UI_TEST_RUNNER="$(UI_TEST_RUNNER)" scripts/ui-test-runner.sh

.PHONY: test-app
test-app: ## Run the UI tests with xcodebuild. They run where ui-test-setup chose, and a run outside the VM needs the pointer and keyboard left alone. A failed run keeps XCTest's event log in .build/DerivedData-test/ui-test-kept-log.txt.gz. Every run ends by listing the processes outside the build it reached
	$(ui_runner) test-app CONFIGURATION="$(CONFIGURATION)"

.PHONY: test-app-select
test-app-select: ## Run only the named UI test classes or methods, e.g. make test-app-select UI_TESTS='TabsUITests PaneTreeUITests/testCommandZLeavesAClosedPaneClosed'. They run where ui-test-setup chose, and a run outside the VM needs the pointer and keyboard left alone. A failed run keeps XCTest's event log in .build/DerivedData-test/ui-test-kept-log.txt.gz. Every run ends by listing the processes outside the build it reached
	$(if $(strip $(value UI_TESTS)),,$(error UI_TESTS is empty. Name the tests to run, or use make test-app for the full suite))
	$(ui_runner) test-app-select CONFIGURATION="$(CONFIGURATION)" EXPECTED_TESTS="$(EXPECTED_TESTS)" UI_TESTS=$(call shell_quote,$(value UI_TESTS))

.PHONY: test-app-shard
test-app-shard: ## Run one shard of the UI tests, e.g. make test-app-shard SHARD=0 SHARDS=3. They run where ui-test-setup chose, and a run outside the VM needs the pointer and keyboard left alone. A failed shard keeps XCTest's event log in .build/DerivedData-test/ui-test-kept-log-shard-SHARD.txt.gz
	$(ui_runner) test-app-shard CONFIGURATION="$(CONFIGURATION)" SHARD="$(SHARD)" SHARDS="$(SHARDS)" UI_CLASSES=$(call shell_quote,$(value UI_CLASSES))

# A failing UI test would otherwise attach a recording of the whole screen, with whatever else is
# on it. The tests keep screenshots of uniterm's own elements instead. The scheme also keeps no
# system attachments and captures screenshots, not recordings, so a direct xcodebuild test
# records nothing either.
.PHONY: test-app-here
test-app-here: ghostty
	UNITERM_UI_RECORD_DIR= UNITERM_UI_KEPT_LOG="$(TEST_DERIVED_DATA)/ui-test-kept-log.txt.gz" $(ui_products) \
		scripts/run-ui-tests.sh $(drop_test_modules) $(XCODEBUILD_TEST) $(UI_TEST_FLAGS) test

# Like test-package-select, an empty list fails instead of running the whole suite. This fails loudly
# when a named class does not exist, so a selection that matches nothing cannot pass.
.PHONY: test-app-select-here
test-app-select-here: ghostty
	$(if $(strip $(value UI_TESTS)),,$(error UI_TESTS is empty. Name the tests to run, or use make test-app for the full suite))
	UNITERM_UI_RECORD_DIR= UNITERM_UI_KEPT_LOG="$(TEST_DERIVED_DATA)/ui-test-kept-log.txt.gz" $(ui_products) \
		scripts/run-ui-test-selection.sh "$(TEST_DERIVED_DATA)" $(call shell_quote,$(value UI_TESTS)) "$(EXPECTED_TESTS)" "$(UI_TEST_TARGET)" $(drop_test_modules) $(XCODEBUILD_TEST) $(UI_TEST_FLAGS)

.PHONY: test-app-shard-here
test-app-shard-here: ghostty
	if [[ -z "$(SHARD)" ]]; then echo "Error: SHARD is empty. Set SHARD to the 0-based shard index" >&2; exit 1; fi; \
	if [[ -z "$(SHARDS)" ]]; then echo "Error: SHARDS is empty. Set SHARDS to the total number of shards" >&2; exit 1; fi; \
	if ! [[ "$(SHARD)" =~ ^[0-9]+$$ ]] || ! [[ "$(SHARDS)" =~ ^[0-9]+$$ ]]; then echo "Error: SHARD and SHARDS must be numbers" >&2; exit 1; fi; \
	if [[ "$(SHARD)" -lt 0 ]] || [[ "$(SHARD)" -ge "$(SHARDS)" ]]; then echo "Error: SHARD $(SHARD) out of range 0..$$(( $(SHARDS) - 1 ))" >&2; exit 1; fi
	@echo "Building test bundle..."
	$(drop_test_modules)
	UNITERM_UI_RECORD_DIR= scripts/run-ui-tests.sh --build-only $(XCODEBUILD_TEST) build-for-testing
	@echo "Enumerating test classes under screen lock..."
	@UNITERM_UI_RECORD_DIR= $(ui_products) scripts/run-ui-tests.sh scripts/list-ui-test-classes.sh $(XCODEBUILD_TEST) >$(TEST_DERIVED_DATA)/class-list.txt
	@echo "Splitting into $(SHARDS) shards..."
	@scripts/shard-ui-tests.sh $(SHARD) $(SHARDS) $(TEST_DERIVED_DATA)/class-list.txt $(TEST_DERIVED_DATA)/shard-$(SHARD)-count.txt scripts/ui-test-class-times.txt '$(UI_CLASSES)' >$(TEST_DERIVED_DATA)/shard-$(SHARD).txt
	@if [[ ! -s $(TEST_DERIVED_DATA)/shard-$(SHARD).txt ]]; then \
		echo "Error: shard $(SHARD) is empty" >&2; exit 1; \
	fi
	@shard_classes=$$(cat $(TEST_DERIVED_DATA)/shard-$(SHARD).txt | tr '\n' ' ' | sed 's/ *$$//'); \
	test_count=$$(cat $(TEST_DERIVED_DATA)/shard-$(SHARD)-count.txt); \
	echo "Shard $(SHARD) of $(SHARDS) runs: $$shard_classes"; \
	echo "Reproduce this shard with: make test-app-select UI_TESTS='$$shard_classes' EXPECTED_TESTS=$$test_count"; \
	echo "Selected $$test_count tests"; \
	UNITERM_UI_RECORD_DIR= UNITERM_UI_KEPT_LOG="$(TEST_DERIVED_DATA)/ui-test-kept-log-shard-$(SHARD).txt.gz" $(ui_products) \
		scripts/run-ui-test-selection.sh "$(TEST_DERIVED_DATA)" "$$shard_classes" "$$test_count" "$(UI_TEST_TARGET)" $(drop_test_modules) $(XCODEBUILD_TEST) $(UI_TEST_FLAGS)

.PHONY: ui-test-times
ui-test-times: ## Refresh scripts/ui-test-class-times.txt, the class times the UI shards balance by, from a CI run whose app shards all passed, e.g. make ui-test-times RUN=50953732520
	$(if $(strip $(RUN)),,$(error RUN is empty. Name a CI run whose app shards all passed))
	scripts/ui-test-class-times.py $(RUN) >scripts/ui-test-class-times.txt.new
	mv scripts/ui-test-class-times.txt.new scripts/ui-test-class-times.txt

.PHONY: package-test-times
package-test-times: ## Refresh scripts/package-test-times.txt, the target times the package jobs split by, from a CI run whose two package jobs passed, e.g. make package-test-times RUN=50953732520
	$(if $(strip $(RUN)),,$(error RUN is empty. Name a CI run whose two package jobs passed))
	scripts/package-test-times.py $(RUN) >scripts/package-test-times.txt.new
	mv scripts/package-test-times.txt.new scripts/package-test-times.txt

.PHONY: ghostty-offline-check
ghostty-offline-check: ## Rebuild the pinned Ghostty with the network off, from the kept caches
	scripts/ghostty-offline-check.sh

.PHONY: test-ghostty-patches
test-ghostty-patches: ## Run the Zig tests that the Ghostty patches add, against the patched source
	scripts/build-ghostty.sh test

.PHONY: swiftpm-offline-check
swiftpm-offline-check: ## Resolve and build the Swift packages with the network off, from the committed pins
	scripts/swiftpm-offline-check.sh

.PHONY: swiftpm-prepare-cache
swiftpm-prepare-cache: ghostty ## Fill the shared SwiftPM cache and verify both resolvers can use it offline
	scripts/swiftpm-offline-check.sh --prepare

##@ Changed files

changed_flags = $(if $(BASE),--base "$(BASE)") $(if $(DRY_RUN),--dry-run) $(if $(FULL_UI),--full-ui)

.PHONY: test-changed
test-changed: ## Run the package and UI tests the uncommitted and untracked changes need, as CI chooses them. BASE=<ref> widens the range, and DRY_RUN=1 prints only the plan
	python3 scripts/ci-select.py local $(changed_flags)

.PHONY: test-package-changed
test-package-changed: ## Run only the package tests that test-changed would run
	python3 scripts/ci-select.py local --kind package $(changed_flags)

.PHONY: test-app-changed
test-app-changed: ## Run only the UI tests that test-changed would run
	python3 scripts/ci-select.py local --kind app $(changed_flags)

# How test-changed runs both kinds of test in one VM run.
.PHONY: test-planned-here
test-planned-here:
	make $(PACKAGE_STEP) PACKAGE_TARGETS='$(PACKAGE_TARGETS)'
	make $(UI_STEP) SHARD=$(SHARD) SHARDS=$(SHARDS) UI_CLASSES='$(UI_CLASSES)'

##@ Lint

.PHONY: fmt
fmt: ## Format Swift sources in place
	swift format --configuration .swift-format --in-place --recursive $(SWIFT_DIRS)

.PHONY: fmt-check
fmt-check: ## Verify Swift formatting without changing files
	swift format lint --strict --configuration .swift-format --recursive $(SWIFT_DIRS)

.PHONY: fmt-select
fmt-select: ## Format only the named files, e.g. make fmt-select FILES='App/AppDelegate.swift'
	$(if $(filter %.swift,$(FILES)),swift format --configuration .swift-format --in-place $(filter %.swift,$(FILES)))

.PHONY: lint
lint: ## Check the scripts parse. make fmt-check checks the Swift formatting
	for script in scripts/*.sh; do bash -n "$$script" || exit 1; done
	sh -n Support/ghostty-bin/ghostty

.PHONY: check-repo-reads
check-repo-reads: ## Fail when a test builds a repo path other than through RepoFile, which the test selection reads
	scripts/check-repo-reads.py --self-test
	scripts/check-repo-reads.py

.PHONY: check-helper-launches
check-helper-launches: ## Fail when a test target can launch a built program it does not depend on, which the test selection would miss
	scripts/check-helper-launches.py --self-test
	scripts/check-helper-launches.py

.PHONY: check-ui-test-map
check-ui-test-map: ## Fail when an app source, a helper, or a UI class has no entry in the UI test map, which the test selection reads
	scripts/check-ui-test-map.py --self-test
	scripts/check-ui-test-map.py

.PHONY: check
check: check-repo-reads check-helper-launches check-ui-test-map check-ghosttykit-imports check-private-webkit check-janet-isolation check-resolved-directory check-file-url-kind check-janet-vendor check-test-defaults check-test-pasteboards check-log-store-tests check-ui-wheel check-external-versions check-no-setenv check-async-continue-after-failure check-path-names ## Check the Swift language mode, the GhosttyKit, private WebKit, and Janet boundaries, that no raw path reaches a terminal start, that file URLs say their kind, the vendored Janet, test defaults domains, test pasteboard names, log store tests, UI test wheels, external versions, that nothing edits the process environment, that no async test sits beside continueAfterFailure = false, that no path is split or tested at a slash by characters, that tests read repo files only through RepoFile, that each test target depends on the programs it can launch, that the UI test map covers the app, and that the sandbox is off
	scripts/check-swift-mode.sh
	scripts/check-sandbox-off.sh --self-test
	scripts/check-sandbox-off.sh

.PHONY: check-test-pasteboards
check-test-pasteboards: ## Fail when Swift code makes a pasteboard whose name can repeat across processes
	scripts/check-test-pasteboards.sh --self-test
	scripts/check-test-pasteboards.sh

.PHONY: check-test-defaults
check-test-defaults: ## Fail when a test opens a named defaults domain without TestDefaults, which leaks a plist
	scripts/check-test-defaults.sh --self-test
	scripts/check-test-defaults.sh

.PHONY: check-log-store-tests
check-log-store-tests: ## Fail when a package test reads the log store outside a LogStoreTests class, or test-package or test-package-shard stops running those classes alone
	scripts/check-log-store-tests.sh --self-test
	scripts/check-log-store-tests.sh

.PHONY: check-ui-wheel
check-ui-wheel: ## Fail when a UI test sends an XCUI wheel outside the shared call, which skips its pointer settle
	scripts/check-ui-wheel.sh --self-test
	scripts/check-ui-wheel.sh

.PHONY: check-external-versions
check-external-versions: ## Fail when an external version moves off 0 without being declared stable
	scripts/check-external-versions.sh --self-test
	scripts/check-external-versions.sh

.PHONY: check-no-setenv
check-no-setenv: ## Fail when code linked into the app or the package test process calls setenv, unsetenv, or putenv
	scripts/check-no-setenv.sh --self-test
	scripts/check-no-setenv.sh

.PHONY: check-async-continue-after-failure
check-async-continue-after-failure: ## Fail when a test file holds an async test and sets continueAfterFailure to false, which lets one failure end the whole test run
	scripts/check-async-continue-after-failure.sh --self-test
	scripts/check-async-continue-after-failure.sh

.PHONY: check-path-names
check-path-names: ## Fail when Swift code splits or tests text at a slash by characters outside PathNames
	scripts/check-path-names.sh --self-test
	scripts/check-path-names.sh

.PHONY: check-file-url-kind
check-file-url-kind: ## Fail when a viewer, WindowKit, or SourceAccess builds a file URL without saying its kind
	scripts/check-file-url-kind.sh --self-test
	scripts/check-file-url-kind.sh

.PHONY: check-resolved-directory
check-resolved-directory: ## Fail when a raw path could reach a terminal session start, or a resolver is built past the app's one
	scripts/check-resolved-directory.sh --self-test
	scripts/check-resolved-directory.sh

.PHONY: check-ghosttykit-imports
check-ghosttykit-imports: ## Fail when any module but TerminalSurface can reach GhosttyKit
	scripts/check-ghosttykit-imports.sh --self-test
	scripts/check-ghosttykit-imports.sh

.PHONY: update-adapter-digest
update-adapter-digest: ## Rewrite the digest of the BrowserInspector sources that the adapter revision reads (commit the result)
	scripts/adapter-digest.sh --write

.PHONY: private-webkit-signatures
private-webkit-signatures: ## Report whether this Mac's WebKit has each private method uniterm calls with the expected signature, and its macOS and WebKit versions. The script also runs alone on a Mac with no checkout
	scripts/private-webkit-signatures.sh

.PHONY: check-private-webkit
check-private-webkit: ## Fail when any module but BrowserInspector reaches private WebKit API
	scripts/check-private-webkit.sh --self-test
	scripts/check-private-webkit.sh

.PHONY: check-janet-isolation
check-janet-isolation: ## Fail when Janet can reach the app process
	scripts/check-janet-isolation.sh --self-test
	scripts/check-janet-isolation.sh

.PHONY: check-janet-vendor
check-janet-vendor: ## Fail when the vendored Janet differs from janet.pin
	scripts/vendor-janet.sh --verify

.PHONY: vendor-janet
vendor-janet: ## Fetch the pinned Janet release, verify it, build the amalgamation, and copy it in. Needs the network
	scripts/vendor-janet.sh

.PHONY: licenses
licenses: ## Collect the license notices for Ghostty, its libraries, the Swift packages, and the web assets into Licenses/
	scripts/collect-licenses.sh

.PHONY: starter-list
starter-list: ghostty ## Generate the browser's starter list from the pinned EasyList snapshot and check it against starter-list.pin. Needs the network
	scripts/fetch-starter-list.sh

.PHONY: record-starter-list
record-starter-list: ghostty ## Generate the starter list and write its hashes into starter-list.pin. Needs the network
	scripts/fetch-starter-list.sh --record

.PHONY: web-assets
web-assets: ## Fetch the pinned Markdown parser and sanitizer, verify them, and copy them in. Needs the network
	scripts/fetch-web-assets.sh

# A full CI run has two package jobs and three app shards side by side, and ghostty-offline-check and
# test-ghostty-patches. Those two run only when no earlier run proved the same Ghostty inputs on the
# same runner image. A pull request runs only the jobs its changed files need. The job targets let a
# failed job be rerun locally on its own. A CI run calls ci-package-job and test-app-shard, not
# ci-package and ci-app, so those two cover everything for a local full run.
.PHONY: ci
ci: ci-package ci-app ghostty-offline-check test-ghostty-patches ## Run every CI job. Includes the 4-minute offline Ghostty rebuild

.PHONY: ci-package
ci-package: fmt-check lint check test-ci test-package test-helper-sandbox swiftpm-offline-check ## Run what CI's two package jobs run: checks, package tests, helper sandbox tests, and the SwiftPM offline check

# What one of CI's macOS jobs runs besides its UI tests: the macOS checks the change needs, around the
# package tests it needs. The plan from scripts/ci-select.py names them. The steps call make by name,
# since a $(MAKE) here would run them under make -n, which the plan reads to compare recipes.
.PHONY: ci-package-job
ci-package-job: ## Run what one CI package job runs, e.g. make ci-package-job SHARD=0 TESTS=shard CHECKS_AFTER=test-helper-sandbox
	case "$(TESTS)" in \
		shard) tests=test-package-shard ;; \
		planned) tests=test-package-planned ;; \
		"") tests= ;; \
		*) echo "Error: TESTS must be shard, planned, or empty" >&2; exit 1 ;; \
	esac; \
	for step in $(CHECKS_BEFORE) $$tests $(CHECKS_AFTER); do \
		make "$$step" SHARD=$(SHARD) PACKAGE_TARGETS='$(PACKAGE_TARGETS)' || exit 1; \
	done

.PHONY: ci-app
ci-app: test-app ## Run the UI tests locally. CI runs test-app-shard for each of three shards instead

.PHONY: ci-select
ci-select:
	python3 scripts/ci-select.py ci

.PHONY: ci-nightly-decide
ci-nightly-decide:
	python3 scripts/ci-nightly.py decide

.PHONY: ci-nightly-report
ci-nightly-report:
	python3 scripts/ci-nightly.py report

.PHONY: ci-full-run-warning
ci-full-run-warning:
	python3 scripts/ci-nightly.py warn

.PHONY: ci-mac-choice
ci-mac-choice:
	bash scripts/ci-mac-choice.sh

.PHONY: ci-rerun-unstarted
ci-rerun-unstarted:
	bash scripts/ci-rerun-unstarted.sh

.PHONY: ci-result
ci-result:
	bash scripts/ci-result.sh

.PHONY: ci-waiting-evidence
ci-waiting-evidence: ## Report from GitHub whether CI has produced what the waiting checks need
	bash scripts/ci-waiting-evidence.sh

.PHONY: ci-first-try-report
ci-first-try-report: ## Report from GitHub how often a pull request's first CI attempt failed and which tests failed, e.g. make ci-first-try-report SINCE=2026-12-05T19:08:00Z
	@if [[ -z "$(SINCE)" ]]; then echo "Error: SINCE is empty. Set SINCE to the window's start, such as 2026-12-05T19:08:00Z" >&2; exit 1; fi
	python3 scripts/ci-first-try-report.py --since "$(SINCE)" $(if $(UNTIL),--until "$(UNTIL)")
