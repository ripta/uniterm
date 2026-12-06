# A REPL pane shows macOS log errors before its first prompt

**Status:** open
**Estimate:** small once the cause is known; no decision if it is the test environment alone.
**Observed:** 2026-12-06, in every REPL screenshot that UI tests kept
**Validation:** not confirmed in the app outside UI tests. Seen only in UI test runs.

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
