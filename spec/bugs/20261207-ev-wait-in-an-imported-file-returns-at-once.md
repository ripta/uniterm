# An `ev/` wait at the top of a file loaded by Janet's `import` still returns at once

**Status:** fixed 2026-12-12
**Fixed:** 2026-12-12. The reported symptom was false: a file loaded by Janet's own `import` or `dofile` already waits.
A run through the host confirmed it. What was wrong was the other loader. A package module that waited failed its
import. The package loader now runs a module's forms with Janet's `run-context`, inside the importing form's fiber, so a
package module that waits finishes loading before its import returns. See "Fix note (2026-12-12)".
**Estimate:** medium; one decision, which way the two loaders agree. Waiting everywhere is the complete option. It
leaves one behavior and breaks no wait that works.
**Observed:** 2026-12-07, while fixing `20261206-ev-sleep-returns-at-once-in-scripts.md`

## Observed

The host now runs Janet's event loop after each top-level form of a script, a package entry, and a REPL entry. A module
that a package loads through the host's own loader fails its import by name when it waits while it loads. A plain file
loaded through Janet's own `import` takes neither path. A top-level `(ev/sleep 1)` in such a file still returns at once,
and the rest of that form is dropped with no error, as before the fix.

## Fix

Either fail the import the same way the host's package loader does, with a message that names the file and says to
call `ev/` functions from a function, or refuse to let Janet's own loader run when the host's loader applies. Check
first whether a script can reach Janet's file `import` at all under the default sandbox, which denies file reads.

## Triage notes (2026-12-10)

Reachable. `install_package_loader` runs only when a package is given (`run_entry` in
`Packages/UnitermKit/Sources/CJanet/uniterm_janet.c`, near line 4359). A plain script keeps Janet's own module paths and
loaders. The default sandbox denies file reads, so `import ./mod` fails there. `--allow fs-read` is grantable, and then
the import loads the file through Janet's own source loader.

Fail or allow. Failing is the complete option. The package loader already fails a wait by name
(`cfun_package_load`, near line 4185), and its test comment says a module must not wait. Allowing leaves the dropped
form with no error, which is the reported bug. Failing is trivial.

Mechanism. Janet's source loader cannot tell the host that a form waited. The fix replaces the `:source` loader, when a
script holds fs-read, with a host function. It shares the parse and compile loop of `cfun_package_load`, and reads the
file in place of a package source. Native and image loaders stay denied by the default sandbox. Check first that path
resolution and `module/cache` still behave as Janet's loader does for `./` and `JANET_PATH` imports.

Regression test. A `ScriptRuntimeTests` case runs `(import ./mod)` with fs-read granted. `mod.janet` holds
`(ev/sleep 0.1) (print "after")`. The test expects the import to fail with a message naming the file. It fails today
because the import returns, with no error.

## Repro

Write `mod.janet` holding `(ev/sleep 1) (print "after")` beside a script that runs `(import ./mod)`, with file reads
allowed. The import returns with no pause.

## Sweep critique

A critic checked the 2026-12-10 estimate before any fix was written. It traced the code and ran nothing.

- **The premise may be false.** `(import ./mod)` goes through `require-1`, the `:source` loader, `dofile`, and
  `run-context`. No fiber on that path masks Janet's event signal. `run-context` guards with `:ydt`, `defer` with
  `:ti`, and the host's form body with `:e`. So a wait in `mod.janet` should reach `run_form`, which runs the loop, the
  way a wait inside an entry's function does. The package loader fails only because `cfun_package_load` continues each
  form on a fresh fiber from C. No run confirmed this trace.
- **The repro comes first.** A package test should run `(import ./mod)` with `fs-read` granted, where `mod.janet` holds
  `(ev/sleep 0.1) (print "after")`. It asserts the bug's own symptom: the import returns in under 0.1 s, or `after` is
  missing. A test that expects the import to fail fails today whether or not the bug exists.
- **Plain and package imports disagree.** UTERM-003's Decision Log entry of 2026-12-07 says "A module that waits while
  it loads fails its import." If a plain import waits, only packages follow that line. The options are to narrow the
  line to packages and close this bug, to make plain imports fail, or to make the package loader wait too. Each one
  amends or reopens a recorded decision.
- **If failing is chosen, the estimate missed three things.** The REPL keeps Janet's loaders and grants `fs-read` the
  same way, so a fix in `run_entry` alone leaves it different. A direct `(dofile "mod.janet")` never reads
  `module/loaders`. A smaller mechanism exists: wrap Janet's own source loader and pass it an `:evaluator` that fails
  on the event signal, so Janet keeps the file read, the sandbox check, and the circular-import check.

The size stays medium either way.

## Repro run (2026-12-10, later sweep)

The critic's trace holds. A scratch C program ran against the vendored `janet.c`, outside the repo. It built the host's
form driver from `install_form_driver`. The driver ran a thunk that does `(import ./mod)`. `mod.janet` held
`(print "mod start") (ev/sleep 0.5) (print "mod after sleep")`.

- `janet_continue` on the driver returned the event signal at once, with the import suspended.
- The loop ran for 0.5 s. Then "mod after sleep" printed, and the thunk went on to the line after the import.

So a wait in a file loaded by plain `import` waits. It does not return at once, and no form is dropped. The reported
symptom does not reproduce through Janet's own loader under the host's driver.

The run was an emulation of the driver. It did not go through `run_entry` or the sandbox. It also did not cover the
REPL or `dofile`. A package test with `fs-read` granted would confirm the result through the host.

What stays open is a design question. UTERM-003's Decision Log line says a module that waits while it loads fails its
import. Only the package loader follows it. The user decides among the three options the critique lists: narrow the
line to packages and close this bug, make plain imports fail, or make the package loader wait too.

## Triage run (2026-12-12, unattended)

A third look reached the same result. The code trace and the 2026-12-10 emulation agree that a plain `import` waits.

A run through the host was tried. The built `ScriptHelper run --allow fs-read` on a script that imports a waiting module exits 69. It needs a running uniterm at its socket. No host run was possible in this session.

No existing package test covers a wait inside a plain `import`. `testAnImportFromADeclaredFileFindsNothing` in `DeclaredFileRunTests.swift` covers only a module without a wait.

The reported symptom is not reproduced. What remains is the design question above, which only the user settles. A package test with `fs-read` granted, asserting that the import waits, would confirm the result through the host.

## Fix note (2026-12-12)

Host run. A scratch test ran three scripts through the real host with `fs-read` granted.

- `(import ./waits)`, where the module sleeps 0.5 s between two prints: status 0, output `start`, `after`, `1`, `end`,
  in 0.73 s.
- `(dofile ".../waits.janet")`: status 0, output `start`, `after`, `end`.
- `(print "end")` alone, as a baseline: 0.02 s.

So the plain loaders wait, and nothing is dropped. The REPL was not run. It installs the same form driver, by trace.

The fix makes the package loader agree with them.

- `Packages/UnitermKit/Sources/CJanet/uniterm_janet.c`: the C loader that ran each module form on a fiber of its own is
  gone. A host function now hands the loader a module's source and a fresh environment, and the loader runs them with
  `run-context`. A failing module raises in the importing code, in a message that names the module's file and line.
- `ControllerRunTests`: `testAPackageModuleThatWaitsFinishesLoadingBeforeItsImportReturns` failed on the unfixed code
  with "a module cannot wait on the event loop while it loads". It covers a nested import that waits too.
  `testAFailingPackageModuleFailsItsImportAndNamesItsFile` covers a parse error, a compile error, and an error raised
  after a wait.
- `DeclaredFileRunTests`: `testAFileThatWaitsWhileItLoadsFinishesBeforeTheScriptGoesOn` pins the plain `import` and
  `dofile` behavior. It passed before the fix, so it pins the behavior and not a bug.

Behavior that changed: a package module may wait while it loads. Three things stay as they were, each with a test in
`ControllerRunTests`.

- A module's error value that is not text reaches the code that catches the import unchanged. A text error gains the
  module's file and line.
- Ctrl-C during a module's wait ends the run with status 130.
- A module prints no compile warning. Janet's `run-context` prints lint warnings, and the entry's compile prints none,
  so the loader turns them off for a module.

UTERM-003's Decision Log has a 2026-12-12 entry that replaces "A module that waits while it loads fails its import."
