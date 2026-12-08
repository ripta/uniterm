# A REPL pane shows macOS log errors before its first prompt

**Status:** open
**Estimate:** small to medium; one non-trivial decision: where uniterm unsets `OS_ACTIVITY_DT_MODE`, in the app's
startup scrub for every pane, or in the REPL helper alone, or nowhere. The test-side fix triage chose cannot work.
The 2026-12-07 sweep's critic disputed the triage (see "Sweep critique").
**Observed:** 2026-12-06, in every REPL screenshot that UI tests kept

## Observed

A REPL pane opened in a UI test shows four lines before `repl:1:>`, such as:

```
uniterm[54555:...] [logging-persist] cannot open file at line 51044 of [f0ca7bba1c]
uniterm[54555:...] [logging-persist] os_unix.c:51044: (2) open(/private/var/db/DetachedSignatures) - No such file or directory
```

The screenshot reviews `uterm-043-m1-suspended-repl-look`, `uterm-043-m1-suspended-narrow-pane`, and
`uterm-054-m1-captures-beside-their-panes` all show them.

## Likely cause

The `uniterm` command reads its own code signature in `CommandCodeIdentity.swift`. The Security framework then opens
the detached signatures database, which does not exist on this Mac, and SQLite logs the miss through `os_log`.

`os_log` copies messages to stderr only when `OS_ACTIVITY_DT_MODE` is set. XCTest sets it for the app it launches, and
the app's children inherit it, so the REPL helper's stderr, which is the pane, gets the lines. If that is the whole
cause, a user never sees them. Nothing in the repo sets or clears that variable.

## Fix

First confirm the cause. Open a REPL in a uniterm started from a terminal, as the hand-check bundle's `launch.sh` does,
and look for the lines. If they are absent, clear `OS_ACTIVITY_DT_MODE` for the app in the UI tests' launch, so review
screenshots show what a user sees. If they show there too, keep the helper's stderr from the pane for that call, or
read the signature where its log cannot reach the pane.

## Triage 2026-12-07

Reproduced, and the cause is narrowed.

- `make test-app-select UI_TESTS='ReplUITests/testASuspendedReplForReview'` showed the two `[logging-persist]` lines
  above `repl:1:>` in the REPL pane of the exported screenshot.
- A throwaway probe in `$TMPDIR` made the same three Security calls as `CommandCodeIdentity.codeDirectoryHash()`
  (`SecCodeCopySelf`, `SecCodeCopyStaticCode`, `SecCodeCopySigningInformation`). With `OS_ACTIVITY_DT_MODE=YES` it
  printed both lines on stderr. Without the variable it printed nothing. The call itself returned success both times.
- `/private/var/db/DetachedSignatures` does not exist on this Mac.
- Nothing under `UITests/`, `App/`, `Packages/`, or `Helpers/` sets or clears `OS_ACTIVITY_DT_MODE`.

Not checked directly: that XCTest sets the variable in the app's environment. The probe and the screenshot fit that
reading, and nothing else in the repo explains it. A user who starts uniterm without the variable cannot see the lines.

Fix would be to set `app.launchEnvironment["OS_ACTIVITY_DT_MODE"]` to an empty value beside the other launch
variables. The regression test asserts that the REPL pane text in `ReplUITests` never holds `logging-persist`. If
XCTest re-injects the variable after the launch environment, this route fails. The next route is the helper's own
spawn environment, which is a product change and would need a decision.

## Sweep critique

A design critic checked the triage estimate on 2026-12-07 and disputed it.

- The test-side fix cannot work. The critic reran the probe. With `OS_ACTIVITY_DT_MODE` set to `YES`, to empty, or to
  `NO`, both lines print. Only an unset variable prints nothing. `app.launchEnvironment` can set a variable but not
  remove it. `InheritedEnvironment.swift` near line 5 says the same of a launch's environment.
- The lines come from the REPL helper. `ScriptSession.connect` calls `codeDirectoryHash()` in the `uniterm` command,
  and the helper's stderr is the pane's pty. The variable reaches it through implicit inheritance of the app's whole
  environment. Under CLAUDE.md "Applet Attributes", keeping or scrubbing it is the user's decision.
- Option A: add the variable to `InheritedEnvironment.names`, the list of variables that describe the process that
  started uniterm. It covers shells and the REPL. It may also stop the app's own log lines mirroring to Xcode's console
  or a `make run` terminal. It may also trip `20261205-environment-test-crashes-ghostty-under-make.md`, if the package
  test process holds the variable. UTERM-074 may replace the scrub mechanism.
- Option B: unset it in the helper's `main`, beside the `DYLD_` scrub in `ScriptHelper/main.swift`. Shells keep it.
  Whether an in-process `unsetenv` stops the mirroring was not tested.
- Option C: change nothing in the product, and accept the lines in test screenshots.
- Not verified: that XCTest sets the variable. The scheme sets no environment, and nothing in the repo sets it.
- Checks to run first: whether the package test process holds the variable, whether an in-process `unsetenv` stops
  the mirroring, and whether the scrub changes the app's own console logging under Xcode.
