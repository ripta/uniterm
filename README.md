# uniterm

uniterm is a unified terminal emulator for macOS. It goes beyond a plain terminal.

A window holds a tree of resizable split panes. Each pane runs one applet. Planned applets include a terminal, a
browser, a data viewer, an image viewer, a text viewer, a map viewer, and a REPL. The REPL scripts uniterm itself in
Janet, a Lisp. See [docs/repl.md](docs/repl.md) for using it. [docs/glossary.md](docs/glossary.md) defines the terms
the docs and specs use.

Each window also has a status bar and a command palette. Both can be docked in different places.

## Status

Early development. The terminal applet runs through libghostty, with tabs and a program mode. A window holds splits that
can be resized, and the app opens several windows. It has a status bar with message history, undo for a closed pane, and
close guards for running programs. Every window's layout is saved and restored across launches. A data viewer opens
CSV, JSON, and `.xlsx` files as tables that sort, filter, and search. The other applets and the command palette are not
built yet.

## Stack

- Swift, with AppKit for windows, panes, and applet hosting.
- SwiftUI for small views, such as status bar segments.
- [libghostty](https://ghostty.org) for terminal emulation.
- [Janet](https://janet-lang.org) for scripting.
- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) for the ZIP container of `.xlsx` files. It is the only
  third-party Swift package. It is pinned to an exact version, and its notice ships in `Licenses/`.

## Building

Prerequisites:

- macOS 26 and Xcode 26.6 (build 17F113). Select it with `xcode-select`.
- The Metal toolchain: `xcodebuild -downloadComponent MetalToolchain`.
- Network access on a cold cache, so the build can download the Zig that `ghostty.pin` names. The first build and
  every Ghostty upgrade need it. That Zig lives in the build's own cache, and the build never uses or changes a Zig
  installed on the machine.

Commands:

- `make build` builds the pinned libghostty, then `uniterm.app`, into `.build/DerivedData`.
- `make run` builds, then runs the app in the foreground, so its logs and any crash show in the terminal.
- `make ui-test-setup` chooses where this machine runs the UI tests. See "Where UI tests run" below.
- `make test` runs the CI gating checks, package tests, and app UI tests. UI tests that run directly on the machine need
  a logged-in desktop session and Accessibility permission for the terminal. The UI tests build into
  `.build/DerivedData-test`, so their test signing never reaches the app that `make build` leaves. `make test-ci` runs
  just the CI gating checks, without Xcode or Zig.
- `make test-app-select UI_TESTS='...'` and `make test-package-select PACKAGE_TESTS='...'` run only the named tests.
  See "Testing while iterating" below.
- `make fuzz` runs the table readers' fuzzer under the address sanitizer, in its own build folder. It tries
  `FUZZ_ITERATIONS` mutated inputs, 5000 by default. `make test-package` runs the same fuzzer at a small count. `make ci`
  does not run `make fuzz`.
- `make fmt`, `make fmt-check`, `make lint`, and `make check` format and check the sources.
- `make test-ghostty-patches` runs the Zig tests that the patches in `ThirdParty/ghostty-patches` add, against the
  patched source. Run it after a change to a patch and after a pin bump. `make ci` runs it.
- `make ghostty-offline-check` proves that the pinned libghostty rebuilds with the network off. It takes about four
  minutes, and `make ci` runs it.
- `make ci` runs every CI job. `make ci-package` runs what the two package jobs run, and `make ci-app` runs every UI
  test. CI splits the UI tests into three shards that run in parallel. A failed shard reruns with
  `make test-app-shard SHARD=n SHARDS=3`. CI splits the package tests into two halves by test target. A failed package
  job reruns with `make ci-package-shard SHARD=n`.
- `make swiftpm-offline-check` proves that the Swift packages resolve and build with the network off. The versions come
  from the committed `Package.resolved` files and the sources from `.cache/swiftpm`. It takes under a minute, and
  `make ci` runs it. CI does not keep `.cache/swiftpm`, so a CI run fetches the packages once before the offline step.
- `make help` lists every target.

GitHub CI runs three kinds of macOS jobs side by side: `package` for the checks, helper sandbox tests, and package
tests in two halves; `app` for the UI tests in three shards; and `ghostty-offline` for the offline Ghostty rebuild and
the Ghostty patches' own tests. That job does its work only when no earlier run proved the same Ghostty inputs on the
same runner image. Otherwise it ends in seconds. The required `ci` check passes only when all of them pass.

GitHub sometimes has no free Mac for a job. The `rerun-unstarted` workflow then reruns that job for free. On a PR whose
author can write to this repo, attempt 5 uses GetMac's paid Macs instead, apart from `ghostty-offline`. Later attempts
go back to GitHub's. Two labels change that for such a PR: `ci/no-fallback` never uses GetMac, and
`ci/force-fallback` uses it from the first attempt. `ci/no-fallback` wins when a PR has both. Adding or removing any
label starts CI again from the beginning, since a rerun does not see new labels.

CI skips the macOS jobs when all changed files are root-level Markdown, Markdown under `spec/`, or the few CI files that
`scripts/ci-changes.sh` names, which `make test-ci` covers on Linux. The lightweight `ci` check still reports a result.
Markdown shipped in the app, such as files under `Licenses/`, still triggers the full build. Manual workflow runs always
build fully. Missing comparison history also falls back to the full build.

`ghostty.pin` records the Ghostty commit and the toolchain that built it. The build fails when the downloaded Zig does
not match `ZIG_SHA256`, or when Xcode or the SDK differ from the pin. It also fails when the extracted Ghostty source does not
match `GHOSTTY_TREE_SHA256`, a hash over every file in the source tree. To bump the pin, set `GHOSTTY_TAG` and
`GHOSTTY_COMMIT`, run `scripts/build-ghostty.sh tree-hash`, record its output as `GHOSTTY_TREE_SHA256`, then update the
toolchain fields.

The libghostty build, the pinned Zig, its package cache, and the artifacts live under `.cache/ghostty` in the main
checkout. Every worktree of the clone uses that one cache. A rebuild of the pinned commit needs no network once that
cache exists. `GHOSTTY_CACHE_DIR` names another cache.

### Testing while iterating

The full UI suite takes about 60 minutes, and the package tests about 2. While iterating on a feature or a fix, run
only the tests the change touches:

```sh
make test-app-select UI_TESTS='TabsUITests PaneTreeUITests/testCommandZLeavesAClosedPaneClosed'
make test-package-select PACKAGE_TESTS='LayoutStoreTests'
```

`UI_TESTS` takes UI test class names, or `Class/testMethod` for a single test. `PACKAGE_TESTS` takes `swift test`
filters. Each name becomes its own `--filter`. Both targets fail when their list is empty, so a partial run never
stands in for a full one.

Pick the classes from what the diff touches, plus any new test. Run the full `make test-app` and `make test-package`
before calling the work done. Run them earlier when a change touches shared UI test helpers or app-wide code.

### Where UI tests run

Each machine saves one choice, `vm` or `host`, in `~/.local/state/uniterm/ui-test-runner`. The first UI run on a machine
with no choice asks for one. Without a terminal to ask in, it stops and says how to choose.

- `vm` runs the tests in a Tart VM named `uniterm-ui`, so the machine's screen, mouse, and keyboard stay free. Each run
  starts the VM, sends it the checkout with its uncommitted changes, and shuts it down. Every run reuses the same VM. A
  VM that cannot start fails the run, and the tests never fall back to the screen. The machine needs no Xcode or newer
  bash for this.
- `host` runs them directly on the machine, which needs the prerequisites above.

`make ui-test-setup` changes the choice. `UI_TEST_RUNNER=vm` or `UI_TEST_RUNNER=host` names it without being asked, and
on a test target it overrides the choice for that run. CI, and a run already inside a VM, always run directly.

Setup for `vm` installs Tart with Homebrew when it is missing. It first marks `softnet`, which Tart depends on, as
trusted in Homebrew. When Homebrew will not install Tart, setup downloads the release that `tart.pin` names, checks
its hash, and installs it in `~/.local/share/uniterm/tart`. Homebrew refuses on a Mac whose Xcode is older than it
accepts, which the pinned Xcode can be. Setup then clones a `uniterm-ci` VM from any account on the machine, which
takes almost no disk space. When there is none it builds a VM from a plain macOS image, a 27 GB download,
and an Xcode archive you download from Apple with your Apple ID. It asks before that download.

A second run waits while the VM is busy. To let two runs go at once, add a second VM with
`make ui-test-setup UI_TEST_RUNNER=vm UI_TEST_VMS=2`. It clones `uniterm-ui` as `uniterm-ui2`, or uses the
`uniterm-ui2` that is already there. The clone shares its disk blocks at first, and grows as the two builds drift apart.
Each VM takes 8 GB of memory while it runs. `UI_TEST_VMS=1` goes back to one VM.

`~/.local/state/uniterm/ui-test-vms` lists the VMs a run may use. A run takes the first free one in that order, and
waits only when all are busy. No run can ask for a particular VM, since it would then wait for a busy one while another
is free. macOS runs two macOS VMs at most, so a third would not help, and a run fails to start while two others are
running.

The result bundle, the logs, and any crash reports from a VM run land in `.build/ui-test-vm/<VM>`, which the next run
in that VM replaces. The run prints the folder when it ends.

Each run also keeps its VM from growing. Before the tests, it deletes macOS's symbolication cache when that passes 5 GB,
and any one-off `.build/swiftpm-*` folder in the VM that no build has used for a day. The folders the Makefile names
stay, and so does one the run names, such as with `SWIFTPM_SCRATCH`.

### Hand checks

Some checks need a person at the Mac. Examples are how a view looks, a trackpad or mouse gesture, a real sign-in, or
VoiceOver. Reports and proposals leave these to the user. The `hand-checks` Claude Code skill in
`.claude/skills/hand-checks/` finds the ones with no record of being done. It writes a guide for each, and builds a
bundle outside the repo that testers can zip and share. The bundle holds an offline page for recording verdicts, and a
`launch.sh` that builds the app and starts it with throwaway state. Testers need only a clone that `make build` works
in. The generated checks are never committed. Each round regenerates them from the current proposals and reports.

## License

MIT. See [LICENSE](LICENSE).
