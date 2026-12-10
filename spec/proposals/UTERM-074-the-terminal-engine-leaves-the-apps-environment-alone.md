# UTERM-074: The Terminal Engine Leaves the App's Environment Alone

**Status:** accepted
**Created:** 2026-11-27
**Updated:** 2026-12-09

## Dependencies

- UTERM-023, which made the `uniterm` command drop loader variables. That scrub runs in the command's own process, and
  this proposal leaves it alone
- UTERM-046, whose M3 added the terminal integration test that the sibling bug ends

## Impacts

None.

## ADR Deviations

None.

## Summary

Starting the terminal engine no longer edits the environment of the whole process. The engine hands each child shell the
environment it should see.

## Motivation

Two bugs share one cause.

The engine edits process-wide state to shape what its children see. `GhosttyTerminalEngine.init` calls
`setenv("GHOSTTY_RESOURCES_DIR", ...)`. `InheritedEnvironment.scrubProcess()` calls `unsetenv` on every inherited
variable the app wants to keep out of shells. Anything else in the process that reads the environment afterwards sees the
edited one. `setenv` and `unsetenv` are also unsafe while another thread calls `getenv`.

In the app this is one engine for the life of the process, so the effect is small. In the package test process it leaks
from one test class to the next.

- The bug "The terminal engine changes the app's own environment" saw `TerminalSessionIntegrationTests` fail after a new
  test started a real engine. One test reported the local hostname. One ended the process with no result.
- The bug "A terminal test ends the test process with no result under `make test-package-select`" traced the silent exit
  to the scrub. The process ends whenever its environment holds a variable that `scrubProcess()` unsets. A clean
  environment passes.

A test that starts a real engine restores the environment by hand today. That is a workaround, and the next such test
must remember it.

The startup scrub has a stated reason. A launch's `environment` can add or replace a variable but never remove one, so
unsetting at startup is the only way to keep a variable out of every shell. Any fix has to keep that guarantee.

## Design Decisions (Settled)

### How the engine shapes the environment its children see

uniterm stops editing the process environment, and carries a seventh libghostty patch to do it. The engine hands each
shell a filtered base environment. libghostty starts once in `main`, takes the resources directory and the scrub list
there, and copies the environment it reads. uniterm calls no `setenv` or `unsetenv`.

The user also kept the check script against `setenv` calls, as its own question.

**Decided by:** user, 2026-12-08

### How the patch and the engine divide the work

Four parts carry out the decision above.

- **The engine gives each child its base environment.** The engine is given a base. The app gives a snapshot of its
  own process environment. A test gives one it builds. The engine filters the base by the scrub list. A patched surface
  option hands the filtered base to libghostty, which uses it where it would have read its own copy of the process.
  Everything libghostty does to a base still happens: its own removals, its `TERM` and `PATH` handling, and shell
  integration. uniterm's own variables and the launch's stay per-surface `env_vars`, as today. libghostty applies those
  last, so uniterm's `GHOSTTY_BIN_DIR` and `PATH` still win over the values libghostty sets.
- **libghostty starts once, at the start of `main`, with the resources directory as an input.** The patch lets that
  one-time start take the resources directory, and the given value wins over an inherited `GHOSTTY_RESOURCES_DIR`. The
  directory stops being a parameter of each engine, since libghostty caches it once for the process. libghostty's own
  `LANG` and `LANGUAGE` edits then happen before AppKit starts a thread. The app takes its base snapshot after that
  start, so shells keep the `LANG` libghostty chose.
- **libghostty copies the environment at start.** Today it keeps a slice of libc's `environ` array, with the length
  counted at start. It reads that slice at every config load and every new surface. The patch makes it copy the
  environment into memory it owns. A later edit by a test or a library can then leave libghostty's view stale, but
  never unsafe. The patched start also takes the scrub list, as names and prefixes, and reads none of those variables.
  Today the startup scrub runs before libghostty starts, so libghostty never sees an inherited `GHOSTTY_LOG` or
  `GHOSTTY_MAC_LAUNCH_SOURCE`. That stays true. The list still lives in one place, in Swift.
- **uniterm calls no `setenv` or `unsetenv`.** `main` reads the `UNITERM_` debug variables without removing them.
  `scrubProcess` goes away. The scrub list stays, as the filter over the base. A check script fails the build when app
  or package source calls `setenv`, `unsetenv`, or `putenv`. The `uniterm` command's loader scrub is the one exception,
  since it runs in its own process.

The review read the pinned libghostty source for this. These facts decided it:

- libghostty has no per-child environment option. A surface's `env_vars` add or replace a variable, and are applied
  last. They cannot remove one. A config line `env = KEY=` only drops `KEY` from that override list.
- The cause of the test crash is traced to source, and not yet run as a probe. `ghostty_init` slices `environ` and
  never re-reads it on macOS. An `unsetenv` of a variable present at launch shifts the array, so the slice ends in a
  null entry. The 2026-12-04 probe in the bug file agrees: scrubbing before the first engine made the test pass.
- The edits reach further than the two the Motivation names. Three test classes set `SHELL`, `ZDOTDIR`, and
  `SSH_AUTH_SOCK` in the process after libghostty has started, and unset `SSH_ASKPASS`. `ghostty_init` itself sets
  `LANG`.
- One more bug has the same cause. The app reads `UNITERM_PLACE_NAMES` from the process after `main` has unset it. So
  the UI tests' "place names off" setting never applies. With no unset, the read works. The debug overrides that name
  another build of the image and document helpers are read the same way, so they start working in debug builds too.
- The "reported the local hostname" failure is not explained by this trace. Nothing here claims to fix it.

Options not taken:

- A one-time process setup before libghostty starts, with a guard against a late call. It needs no patch. It keeps the
  process edit, leaves the `UNITERM_PLACE_NAMES` read broken, makes `ZDOTDIR` one per test process, and lets the scrub
  test prove something only when the launch environment happens to hold a scrubbed variable.
- A child process for each test that starts an engine. The scrub test would still crash, since its own `setUp` starts
  an engine before the scrub runs.
- A smaller patch that only removes variables per surface. Tests would still edit the process for `ZDOTDIR`.
- The same patch without the copy at start. Any later edit by a test or a library would bring the crash back.
- Dropping the startup scrub. Shells would inherit `MAKEFLAGS`, `TMUX`, and the rest again, which the scrub shipped to
  stop.
- Today's hand restore. The user ruled out a test-side fix on 2026-12-05.

The patch would be the seventh that uniterm carries. Each one is reapplied when the libghostty pin moves.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

### Who picks the shell a new terminal runs

uniterm passes no command for a plain shell. libghostty picks the shell when it loads a config. It takes the process's
`SHELL` when uniterm was started from a terminal, and the passwd entry's shell otherwise. Three test classes set `SHELL`
in the process to get zsh. They can no longer do that.

The engine takes an optional shell, and replay uses the same value. When none is given, both behave as today. The
tests give zsh. The app gives none, so libghostty keeps picking the app's shell, and the app's behavior does not
change.

The user kept libghostty's pick for the app knowing what it leaves. The pick is a hidden flow: it depends on `SHELL`,
`TERM_PROGRAM`, and how uniterm was started. A uniterm started from a terminal can still run `SHELL` in a new tab and
the login shell in a restored one.

Replay is part of this because it picks its own shell, from the passwd entry first. The replay test asserts zsh, so
today it passes only for a developer whose login shell is zsh. For anyone else it also reads their own dotfiles, which
the test's sandbox exists to prevent.

Options not taken:

- The same input without replay. The replay test stays tied to the developer's login shell.
- No change. The zsh tests then run whatever shell the developer has.
- uniterm always picks the shell by one rule, the passwd entry first, for new shells and replay alike. It removes
  libghostty's hidden pick, and it fixes a real difference: a uniterm started from a terminal can run one shell in a new
  tab and another in a restored one. It also changes which shell such a uniterm runs, from `SHELL` to the passwd shell.
  That is a change to the app's behavior that the Motivation does not ask for, so the user decides it.
- uniterm always picks by a copy of libghostty's rule. The copy would drift each time the pin moves.
- A patch that reads `SHELL` from the handed-over environment. libghostty's gate on `TERM_PROGRAM` would still ignore
  it in a test process, so the patch would have to grow.

**Decided by:** user, 2026-12-08

### How a given shell reaches libghostty

The engine writes the given shell into the config it generates, as the command. libghostty treats a command from its
config the way it treats its own pick, with the same login wrapping and the same shell integration. The engine keeps
the value, so a config rebuilt after a palette change still names it.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

## Design Decisions (Open)

None.

## Risks

- **A libghostty pin move breaks the patch** — likelihood: medium, impact: medium. The patch touches libghostty's
  start, its environment handling, and its surface options. Mitigation: the build stops when a patch does not apply,
  and M1's checks fail when the patched behavior is lost.
- **A variable the scrub keeps out of shells reaches one** — likelihood: low, impact: medium. Mitigation: the scrub
  list's own tests stay, and M2 checks that a shell sees none of the scrubbed variables when its base holds them.
- **A shell loses a variable libghostty used to settle for it** — likelihood: low, impact: medium. libghostty chooses
  a `LANG` at start, and removes loader and launch variables from each child's base. Mitigation: the patch swaps the
  base inside libghostty's own function, so its removals still run. The app takes its snapshot after the start. M1
  and M2 check them.
- **The "reported the local hostname" failure has another cause** — likelihood: low, impact: medium. The trace does
  not explain it. Mitigation: its bug file stays open until full package runs show it gone, and M2 records those runs.

## Milestones

### M1: libghostty takes a child's base environment and owns its copy

**Status:** NOT STARTED

The seventh patch, with the checks that prove it.

- A surface given a base environment starts its child from that base, not from libghostty's copy of the process.
- libghostty's own removals still apply to a handed-over base. The base holds libghostty's Xcode marker and the loader
  variables it removes with it, none of which is on the scrub list. A shell sees none of them.
- A regression test removes a variable that was present at launch, after an engine has started. A second engine and a
  new shell then start without a crash.
- libghostty's start takes the resources directory, and uses it over an inherited `GHOSTTY_RESOURCES_DIR`.
- libghostty's start ignores an inherited `GHOSTTY_LOG`, `GHOSTTY_MAC_LAUNCH_SOURCE`, and `GHOSTTY_RESOURCES_DIR`. The
  check runs in a process of its own, since libghostty starts once per process. It starts that process with
  `GHOSTTY_MAC_LAUNCH_SOURCE=app` and creates a surface after the start. libghostty still treats the process as not
  started from the desktop, and its own copy still holds `LANG`.
- The As built block lists each variable libghostty still reads from its own copy and not from the base, such as the
  `HOME` its bash integration uses.

### M2: The engine leaves the process environment alone

**Status:** NOT STARTED

- Starting a real engine in a test leaves the process environment as it found it.
- A shell started by the engine sees none of the scrubbed variables, even when its base holds them.
- `TerminalSessionIntegrationTests/testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity` passes under
  `make test-package-select` with a scrubbed variable in the environment.
- The hand-written environment restore in the tests that start a real engine is gone. Those tests no longer set or
  unset a variable in the process. The one exception is M1's regression test.
- A shell of a uniterm started with no `LANG` sees the `LANG` libghostty chose. The check states the `LANG` its own
  process needs.
- uniterm's `GHOSTTY_BIN_DIR` and `PATH` still reach a shell, and a launch's own value still wins over both. The
  engine takes `PATH` from its given base, not from the process.
- The package tests start libghostty through one shared entry, which gives it the resources directory.
- A libghostty start that fails still shows the app's launch failure message.
- A debug build started with `UNITERM_PLACE_NAMES=off` asks for no place names.
- The check script fails on a `setenv`, `unsetenv`, or `putenv` call in code linked into the app or the package test
  process. It leaves out vendored code and separate executables by rule, and allows M1's regression test.
- A test that gives the engine zsh gets zsh for a new shell and for a replay, whatever the developer's own shell is.
  After a palette change, a new session still runs the given shell.
- The results of three full package runs are recorded in the As built block, with any "local hostname" failure.

## Decision Log

- 2026-11-27: Filed as a draft from bug triage. Both bugs trace to the process-wide environment edits. Nothing is
  decided.
- 2026-12-05: Two more bug files about the same test crash now point here. The user chose to fix them through this
  proposal, with no interim test-side fix.
- 2026-12-08: Review start: 2 milestones, 0 settled decisions, 2 risks, no `Live after` lines, no queue rows, no
  out-of-scope statements. The user asked for an autonomous review of the open question. Baseline is the commit "Hand
  the remaining scrubbed-environment test bugs to the engine environment proposal".
- 2026-12-08: (autonomous, addition) The engine builds each child's whole environment and hands it over through a
  libghostty patch. libghostty starts once in `main`, takes the resources directory there, and copies the environment
  it reads. uniterm calls no `setenv` or `unsetenv`. Converged in one pass. The additions are the copy at start and
  the check script against `setenv` calls. M1's first check is answered: the pinned libghostty has no per-child
  environment option.
- 2026-12-08: (autonomous, addition) The engine takes an optional shell, writes it into its generated config, and gives
  replay the same value. The replay half is the addition: replay's shell pick was never caused by a process edit. The tests give zsh, and the app gives none. Converged in one pass. Dissent left standing: the critic
  called "uniterm always picks the shell, passwd entry first" the most correct option. It changes the app's shell for
  a uniterm started from a terminal, so it waits for the user.
- 2026-12-08: (autonomous) Risks rewritten. "libghostty has no per-child environment option" is now a fact, so its
  risk is replaced by the pin-move risk. Two risks added: a variable libghostty used to settle, and the unexplained
  "local hostname" failure.
- 2026-12-08: (autonomous) Coherence review, first pass. Three fixes to the environment decision. Only the filtered
  base replaces libghostty's base, and uniterm's variables stay `env_vars`, since libghostty overwrites
  `GHOSTTY_BIN_DIR`, `PATH`, and `TERM_PROGRAM` after the base. The patch swaps the base inside libghostty's own
  function, so uniterm copies none of libghostty's removals. The patched start takes the scrub list as an input. Six
  findings became M2 checks.
- 2026-12-08: (autonomous) Coherence review, re-check pass: converged, with no design-level finding. Four findings
  became M2 checks. Risk review: every risk carries a likelihood, an impact, and a mitigation. No one-way door and no
  version skew, since libghostty ships inside the app and a redeploy reverts the change.
- 2026-12-08: Review gate: kept all. The user kept the patch with the copy at start, the shell input for tests with
  the app's pick unchanged, and the check script. The user chose to rewrite M1 as the libghostty patch and keep the
  engine, app, and test work in M2. M1 used to read "The per-child environment option is settled", with a check that
  the user rules on the result. The review answered it: the pinned libghostty has no such option.
- 2026-12-08: The settled decisions were split by who decided. The user's two gate picks are recorded in the options'
  own words. The mechanism under each stays the review's. A wrong claim was corrected: no proposal decided the startup
  scrub of inherited variables. It shipped in the commit "Give shells a clean environment that names uniterm as the
  terminal". UTERM-023 covers only the `uniterm` command's loader scrub.
- 2026-12-08: The user accepted the proposal. No decision earns an ADR. The one rule that reaches past the engine is
  that uniterm never edits its process environment, and the check script guards it.
- 2026-12-09: Scheduled as UTERM-074 M1-M2 in queue.md.

## References

- The bug "The terminal engine changes the app's own environment"
- The bug "A terminal test ends the test process with no result under `make test-package-select`"
- The bug "The scrubbed-environment terminal test crashes when the run's environment holds a variable it scrubs"
- The bug "The scrubbed environment test crashes the test process when a scrubbed variable was set at launch"
- UTERM-023: loader variables and the startup scrub
- UTERM-046: deterministic package test flakes
