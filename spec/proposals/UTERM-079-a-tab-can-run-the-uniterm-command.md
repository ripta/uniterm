# UTERM-079: A Tab Can Run the uniterm Command

**Status:** implemented
**Created:** 2026-12-10
**Updated:** 2026-12-21

## Dependencies

- UTERM-003, which makes a symlink to the app's helper the designed route for `uniterm run`

## Impacts

- UTERM-003 — "How `uniterm run` reaches the app" and the installer's usual-folders list. This proposal changes the
  list it shipped, and a second instance's tabs no longer fall back to the well-known address. UTERM-003 is
  implemented, so it gets a "Superseded in part by UTERM-079" marker when the work lands.

## ADR Deviations

None.

## Summary

A user who follows the examples can run `uniterm run` from a uniterm tab. The docs name the install step. The default install folder reaches `PATH`. Which uniterm a tab's command talks to is a decision the user made on purpose.

## Motivation

`examples/menu-bar/menu-bar-icon.janet`, `examples/presenter/presenter.janet`, and `docs/scripting.md` say to run `uniterm run` from a tab. A fresh tab answers "command not found".

- The command lives at `Contents/Helpers/uniterm`. A pane's `PATH` starts as the app's, without uniterm's own folder.
  uniterm turns on the shell integration's `path` feature and points `GHOSTTY_BIN_DIR` at
  `Contents/Resources/ghostty-bin`. An integrated zsh or bash appends that folder to `PATH`, and zsh does so after its
  startup files. The folder holds only the `ghostty` stub.
- The app menu has Install Command Line Tool. It writes a symlink into a folder the user picks, `~/.local/bin` by default. No doc names the step. The title lives as two inline literals in `StandardCommands.swift`, "Install Command Line Tool" for the command and the same with an ellipsis for the menu item. It is not a named constant. `AppDelegate.swift` repeats it as its own literal for the panel title, and `ScriptCommandLocation.swift` names it in an error message.
- `ScriptCommandInstaller.swift` lists `~/.local/bin` among the usual `PATH` folders, so the installer's `PATH` note never prints for the default. A stock `PATH` does not hold that folder. A docs-only fix still ends in "command not found". The list is `/usr/local/bin`, `/opt/homebrew/bin`, `/opt/local/bin`, `/usr/bin`, `/bin`, `~/.local/bin`, and `~/bin`. The installer checks the chosen folder against that list and never reads a real `PATH`. The app's own `PATH` is launchd's, not the user's shell's.
- No Swift source in the app sets `UNITERM_SOCKET` for a pane. A pane's base environment drops every `UNITERM_` variable, through `InheritedEnvironment.prefixes`. The only place that sets `UNITERM_SOCKET` is the launch of a native controller's child. The REPL's launch adds `UNITERM_REPL_TOKEN` to its own environment, a precedent for a variable the host adds on purpose.
- Without `--socket` or `UNITERM_SOCKET`, the helper uses one well-known address for each user, `~/Library/Application Support/uniterm/run/uniterm.sock`. It is not per bundle, per build, or per instance. The first instance to start owns it through a lock, and a later instance never claims it. So a tab in a second uniterm reaches the first one. Every instance also listens on its own `<pid>.sock` in the same folder.
- UTERM-003 itself says the first instance owns the address. Its after-quit rule and its precedence rule are the entries marked as work-queue best guesses, not decisions the user made. The project rule on applet attributes makes hidden state flow a decision for the user.
- A debug build honors `UNITERM_SCRIPT_DIR`, and UI tests set it, so a test's app listens in its own folder. The helper never reads that folder. A bare `uniterm run` in a UI-test app's tab would reach the user's real app. Every UI test passes `--socket` today, so none does.
- `Contents/Helpers` also holds `ImageDecoder`, `DocumentDecoder`, `ListConverter`, and `ChildGuard`. Putting the folder on every pane's `PATH` shows them to every shell.
- `docs/scripting.md` first names `uniterm run` in prose about packages. Its first `uniterm open` comes in the budget table. Its first runnable `uniterm run` example comes after both. A reader in another shell meets all of them before any install step.

The bug is filed as `spec/bugs/20261206-examples-say-uniterm-run-and-a-tab-has-no-such-command.md`.

## Design Decisions (Settled)

### How does a default-folder install reach `PATH`?

Candidates weighed: docs only; the installer's `PATH` note on a stock-`PATH` list; a default folder on a stock `PATH`;
the installer editing the shell's startup file; the installer reading the real `PATH` through the user's login shell; a
new command-only folder on a pane's `PATH`; and that folder combined with the note and the docs.

Chosen: a tab finds the command through the folder uniterm already gives every pane, and the installer tells the truth
for shells outside uniterm. Three parts:

- `Contents/Resources/ghostty-bin` gains a relative symlink `uniterm` to `../../Helpers/uniterm`. Its realpath stays in
  the bundle, so the location check passes. The folder still holds none of the other helpers. The bundle folder keeps its
  name, since a shell that outlives an app update still holds the old `GHOSTTY_BIN_DIR`. Only the Swift names and doc
  comments change to say it is uniterm's pane command folder, not only Ghostty's.
- `launchEnvironment` appends that folder to a pane's `PATH` itself, beside `GHOSTTY_BIN_DIR`. uniterm then puts it there
  on purpose. The integration's `path` feature appends it again after the shell's startup files, so a `.zshrc` that sets
  `PATH` outright still keeps it. A shell with no integration, such as macOS `/bin/bash` 3.2, gets the launch's copy.
- The installer's usual-folders list drops `~/.local/bin` and `~/bin`. So the note prints for the default folder, and it
  names the exact line to add to the shell's `PATH`. This changes behavior UTERM-003 shipped. That list was a work-queue
  best guess there.

A new folder that only `launchEnvironment` adds is lost when a startup file sets `PATH` outright. That is why the folder
the integration re-adds wins over a new one. Editing the user's startup files risks files the user manages with other
tools. Running the login shell can hang, and it runs startup files with side effects. `/usr/local/bin` needs admin
rights, and `/opt/homebrew/bin` belongs to Homebrew. Docs alone leave the installer silent and wrong for the default.

A tab runs its own bundle's command unless an installed `uniterm` comes earlier on `PATH`. The folder is appended, so
an install into `~/.local/bin` that points at another bundle wins. The app's code-identity check refuses a command from
another build with a message that names this app's own command. The version hello cannot tell the two apart at version
0.

The command's reach into a tab now rides partly on the shell integration's `path` feature. uniterm sets both that
feature and the folder explicitly, and appends the folder itself too.

**Decided by:** user, 2026-12-15

### Does a pane get `UNITERM_SOCKET`?

Candidates weighed: no change, with the docs saying a second uniterm's tab reaches the first; every pane naming its
instance's `<pid>.sock`; only a non-owner instance's panes naming their `<pid>.sock`; and every pane naming its
instance's longest-lived address.

Chosen: every pane's launch environment sets `UNITERM_SOCKET` to the address its own instance answers on that outlives
the instance. An instance that holds the well-known address in its script folder names that path. Any other instance
names its `<pid>.sock`, including an instance whose scripting failed to start, so a bare command there answers "not
reachable" instead of reaching another app. Scripting starts before any window opens, so the address is decided before
the first pane launches. A tab's command then talks to the app it runs in, including a UI-test app, which holds the
well-known address of its own folder. `--socket` still wins. The value sits in `launchEnvironment`'s chosen variables,
so a launch's own value wins over it. A uniterm started from a tab does not inherit it, because the `UNITERM_` scrub
removes it.

Naming `<pid>.sock` everywhere breaks a tmux server started in a tab across a uniterm restart. The server keeps the old
address and gets "not reachable", where today it reaches the new owner. Naming the well-known path for the owner keeps
today's behavior for those panes. Setting nothing in the owner's panes leaves them on ambient resolution. That reading
also leaves a UI-test app's panes unset, so they reach the user's real app.

A process that outlives a non-owner instance, such as tmux started there, gets "not reachable" after that instance
quits. Today it would reach a different app without saying so.

Version skew: every helper version already reads `UNITERM_SOCKET`, so app and helper agree in both directions.

**Decided by:** user, 2026-12-15

### What does a uniterm started from a uniterm tab do with the parent's pane folder?

A uniterm started from a tab, such as by `make run`, inherits that tab's `PATH`, and the parent's pane command folder
is on it. The parent's folder comes first, so a bare `uniterm` in the child's tabs runs the parent's command, which the
child refuses as another build's.

Candidates weighed: no change, leaving the refusal; dropping entries equal to the parent's `GHOSTTY_BIN_DIR`; dropping
any entry shaped like a uniterm bundle's pane folder; prepending the child's own folder; and dropping the inherited
`PATH` entirely.

Chosen: the engine drops from its base `PATH` every entry equal to the `GHOSTTY_BIN_DIR` it inherited, read before the
`GHOSTTY_` scrub removes that variable. One terminal's private folder then never rides into the next, which is the
reason the scrub exists. Each instance applies the rule, so a chain of launches cleans up at every step. An installed
`uniterm` earlier on `PATH` still wins, as the `PATH` decision accepts.

The rule also drops Ghostty.app's folder from a uniterm started in a Ghostty tab. `ghostty` in those panes then reaches
uniterm's stub, as it already does in a uniterm started from the Dock.

Prepending makes `ghostty` reach the stub for a uniterm started from Ghostty, and still loses to a startup file. A
match by bundle shape is a heuristic for the same case. Dropping all of the inherited `PATH` breaks a `make run` from a
direnv or nix shell, which the problem does not need.

**Decided by:** user, 2026-12-15

### Where do the docs put the install step?

Candidates weighed: a section at the top of `docs/scripting.md` plus an install line in each example header; the
section alone; a paragraph just before the first runnable command; a paragraph at the first `uniterm run` only; and the
section with each header fixed on its own terms.

Chosen: a short section after the page's intro, before Identities. It says a uniterm tab already has the `uniterm`
command, and any other shell needs Install Command Line Tool and the `PATH` line its note names. It also says what to do
in a tab whose shell has no integration and whose startup file sets `PATH` outright: keep `$PATH` in the assignment, or
install the command. Each example header is fixed on its own terms:

- The presenter's header says it must run in a uniterm terminal pane, which its own check enforces. It gets no install
  line, since installing for another shell leads only to that refusal.
- The menu bar icon's header already says to run it from a uniterm tab, which now works. It stays as it is.

The headers name no menu title, so the only copy of the title outside the code is in the docs the package test reads.

A section anywhere later leaves `uniterm run` at line 339, or `uniterm open` and `uniterm ask` in the Budgets table,
ahead of the step. An install line in the presenter's header would send a reader in another terminal to a refusal.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

## Design Decisions (Open)

None.

## Risks

- **A docs test tied to a literal string checks nothing** — likelihood: high, impact: medium. Mitigation: the test reads the menu title from `StandardCommands.swift`, as `ProgramBudgetDocsTests` ties its docs to code constants. The title is an inline literal today, so the test reads it from `StandardCommands.make(app:)` through `@testable import WindowKit`, or the title becomes a named constant.
- **A tab's command survives a startup file that sets `PATH` only through Ghostty's integration script** —
  likelihood: medium, impact: medium. The zsh integration re-adds `GHOSTTY_BIN_DIR` after the startup files. libghostty
  is pinned, and a pin bump can change that script. Mitigation: M1's check that a tab whose `.zshrc` sets `PATH`
  outright still runs `uniterm` stays in the suite, so a bump that breaks it fails a test.
- **A reused PID points an old shell at an unrelated instance** — likelihood: low, impact: low. A process that outlives
  a non-owner instance, such as tmux, keeps that instance's `<pid>.sock`. A later uniterm that gets the same PID binds
  that name, and the old shell's command reaches it. Accepted: the run folder belongs to the user alone, so the other
  instance is the same user's. The outcome is the one every tab has today, reaching an instance it did not start in.
  Putting a start token in the name would change the stale-socket rule for an edge this rare.

## Milestones

### M1: A tab runs its own app's command against its own app

**Status:** DONE

- A fresh zsh tab on a stock `PATH` runs `uniterm` with no install, including when `.zshrc` sets `PATH` outright.
- A `/bin/bash` tab and a tab that launches a program directly both resolve `uniterm` from the pane command folder.
- The pane command folder holds the `ghostty` stub and the `uniterm` link, and nothing else from `Contents/Helpers`.
- `codesign --verify --strict` passes on the built app with the link in place.
- The built bundle holds the link, and the build phase that copies the folder lists it among its outputs.
- The doc comment on the `UNITERM_` scrub says what the prefix now covers, `UNITERM_SOCKET` included.
- A pane's environment names its instance's well-known path when the instance holds one, and its `<pid>.sock`
  otherwise. A launch's own `UNITERM_SOCKET` wins over it.
- A bare `uniterm run` in a UI-test app's tab reaches that app, not another running uniterm.
- A uniterm started from a uniterm tab does not inherit the tab's `UNITERM_SOCKET`.
- The error for an unreachable address taken from `UNITERM_SOCKET` names the variable. It says the instance may have
  quit or be running without scripting, and names `--socket` for reaching another uniterm. It does not offer clearing
  the variable as the fix.
- No pane launches before its instance's address is decided. Either the listener starts before the engine is built
  and the engine takes the address at construction, or a test shows the address reaches the engine before the first
  pane launches.
- With scripting failed, a bare command in a tab names that instance's `<pid>.sock`. That holds when the script folder
  itself could not be made too: the pane still names the `<pid>.sock` path the instance would have used, and never
  falls back to the well-known address. An instance with no home folder has no path to name and sets none. Amended
  2026-12-21; see Decision Log.
- A `~/.local/bin/uniterm` linked to another build, run in a tab, gets the code-identity refusal that names this app's
  own command.
- A uniterm started with `PATH` holding the parent's pane folder and `GHOSTTY_BIN_DIR` set resolves `uniterm` to its
  own bundle.

**As built:**

- The `uniterm` link is made by the copy build phase, with `ln -sfn` after its `rsync`, and listed among the phase's
  outputs. It is not committed to `Support/ghostty-bin`, where it would dangle in the source tree that the package
  tests point their panes at. The package tests build a pane command folder of their own with a stand-in command, so
  they prove the shell's lookup. The UI tests and `test-helper-sandbox` prove the link in the built bundle.
- The listener starts before the engine through a small start step in `ScriptHost`, and the engine takes its pane
  address as a required argument. The first of the two options this milestone names was workable, so the fallback of a
  later hand-off was not needed. A test of the address reaching the engine before the first pane is the engine's own
  signature plus a child that sees the address on its first launch.
- When the home folder is unknown and the script folder cannot be made, no `UNITERM_SOCKET` is set. No command can
  find an address then either.
- A `PATH` that is empty gains only the pane command folder, so no empty entry reads as the current directory.
- The REPL's own copy of the unreachable text is unchanged. Its socket always comes from the `--socket` flag that the app
  passes, so the variable's text cannot apply there.
- The bundle check is `scripts/check-pane-command-folder.sh`, which `make test-helper-sandbox` runs against the built
  app. It also runs `codesign --verify --strict` on the whole app.
- A bash 3.2 tab reports no prompt, so its test types the command at once and waits for the command's output.
- The package check scope ran in the VM, and the UI classes `PaneCommandUITests`, `ScriptRunUITests`, and
  `TerminalUITests` ran in the VM. Neither run left a crash report.

### M2: Other shells are told how to install the command

**Status:** DONE

- Installing into `~/.local/bin` or `~/bin` prints the `PATH` note, and the note names the exact line to add.
  `ScriptCommandInstallerTests` pins both folders.
- The note is true for a user who already has the folder on `PATH`: it says to add the line if the folder is not
  there. It gives the line for zsh and bash, and for fish when `SHELL` names fish.
- `docs/scripting.md` has the install section before Identities, and it covers the no-integration startup-file case.
- The docs section says a process started in a tab, such as a tmux server, keeps that tab's `UNITERM_SOCKET`, and
  names `--socket` for reaching another uniterm.
- UTERM-003's installer-list and address decisions carry a "Superseded in part by UTERM-079" marker, with a Decision
  Log entry there.
- The presenter's header says it must run in a uniterm terminal pane.
- A package test reads the menu title from the code and finds it in the docs section.

**As built:**

- The installer's usual list is `/usr/local/bin`, `/opt/homebrew/bin`, `/opt/local/bin`, `/usr/bin`, and `/bin`. The
  note for any other folder says to add the line if the folder is not already on `PATH`. `ScriptCommandInstaller.pathLines`
  builds the lines. zsh and bash always get an `export` naming `~/.zshrc` and `~/.bash_profile`, and a `SHELL` whose
  last component is `fish` adds `fish_add_path` for `~/.config/fish/config.fish`. A folder under the home is written as
  `$HOME/...`.
- A folder whose path holds a double quote, a backslash, a dollar sign, a backtick, a colon, an exclamation mark, or a
  line break gets a note that asks the user to add the folder, and no line. Double quotes would not keep the name
  literal, a colon would split `PATH`, and an exclamation mark triggers history expansion when pasted. This is a run
  best guess.
- The title is `CommandLineToolTitle.install` in `ScriptWire`, the one module that `WindowKit` and `ScriptRuntime` both
  depend on. `check-janet-isolation.sh` forbids `WindowKitTests` from importing `ScriptRuntime`, so the refusal text in
  `ScriptCommandLocation` is built from that constant. `CommandTitles.installCommandLineTool` in `WindowKit` is an alias
  for the save panel. The command, its menu item with an ellipsis, and the panel use it, and `ScriptCommandTests` and
  `CommandLineToolDocsTests` each pin their side to the one constant.
- `docs/scripting.md` has "Running the uniterm Command" before Identities. `CommandLineToolDocsTests` cuts it by its
  heading and checks the title, the installer's zsh line, `UNITERM_SOCKET`, `--socket`, tmux, and the no-integration
  advice. The tmux text says a server in the first uniterm's tab keeps the well-known address, and one in any other
  tab loses its uniterm when that one quits.
- UTERM-003's address bullet and installer bullet carry the supersession marker, with a Decision Log entry there. The
  presenter's header says it runs in a uniterm terminal pane. The menu-bar example stays.
- The package scope ran in the VM: `ScriptCommandInstallerTests`, `ProgramBudgetDocsTests`, `CommandLineToolDocsTests`,
  `ScriptCommandTests`, `CommandMenuTests`, `LaunchGateTests`, `CommandRegistryTests`, and `CommandPaletteTests`, 112
  tests. The app builds in the VM. No UI class tests the install command or its title, so none ran.

## Decision Log

- 2026-12-10: Drafted from the bug file after a triage run. The user chose to open a proposal over fixing it now.
- 2026-12-15 (discovery run): Facts checked against the code before design review. Corrections of fact: Motivation said
  the title appears "only at `App/AppDelegate.swift:1096`", that `Contents/Helpers` "also holds `ImageDecoder` and
  `DocumentDecoder`", that "UTERM-003's entries on this are work-queue best guesses", and that the docs use "`uniterm
  open` and `uniterm ask` from a terminal before its first `uniterm run`". The installer option said "not on the app's
  `PATH`", which the app cannot see as the user's. Added: how the well-known address is chosen and owned, the pane
  environment's `UNITERM_` scrub, and the UI-test case. No decision was made.
- 2026-12-15: Review start: 1 milestone, 0 settled decisions, 1 risk, 0 `**Live after:**` lines or row gates; no
  out-of-scope statements; at commit "Record what discovery found for the six draft proposals". The user asked for an
  autonomous review of the three open questions.
- 2026-12-15: Correction of fact in Motivation. It said "A pane's `PATH` is the app's, without uniterm's own folder."
  An integrated shell also appends `GHOSTTY_BIN_DIR`, which uniterm points at `Contents/Resources/ghostty-bin`. Added
  that every instance listens on its own `<pid>.sock`.
- 2026-12-15 (autonomous): A tab finds the command through `Contents/Resources/ghostty-bin`, which gains a symlink to
  the helper and which `launchEnvironment` appends to `PATH`. The installer's note prints for `~/.local/bin` and
  `~/bin`. The folder the integration re-adds survives a startup file that sets `PATH` outright, and a new folder does
  not. Converged in 1 pass.
- 2026-12-15 (autonomous): Every pane gets `UNITERM_SOCKET`, naming its instance's well-known path when it holds one
  and its `<pid>.sock` otherwise. A tab's command reaches its own app, and a tmux server in an owner's tab keeps
  working across a restart. Converged in 1 pass.
- 2026-12-15 (autonomous): The install step goes in a section at the top of `docs/scripting.md`. The presenter's header
  says it needs a uniterm pane, and the menu bar icon's header stays. An install line in the presenter's header would
  lead to the presenter's own refusal. Converged in 1 pass.
- 2026-12-15: Milestones rewritten for the settled decisions. M1 builds the tab's command and socket. M2 builds the
  installer note and the docs. The old check "a fresh tab that followed the docs runs `uniterm run`" no longer tests
  anything, since a tab needs no docs now.
- 2026-12-15 (autonomous): Coherence review. A uniterm started from a tab drops the inherited `GHOSTTY_BIN_DIR` from its
  base `PATH`, so the parent's pane folder does not shadow its own command. Converged in 1 pass.
- 2026-12-15 (autonomous): Coherence review. An instance whose scripting failed names its `<pid>.sock` in its panes, as
  the socket decision's "any other instance" already says. Made explicit. Converged in 1 pass.
- 2026-12-15: Coherence review fixes. The `PATH` decision cited the version handshake for refusing another build's
  command. The code-identity check refuses it, since the hello cannot tell at version 0. The bundle folder keeps its
  name. Impacts now names UTERM-003. Two risks added. Checks routed: the link in the built bundle and build phase
  outputs, the scrub's doc comment, the address handed to the engine at build time, and the nested-launch `PATH` (M1).
  Also the note's conditional wording and shell syntax, tmux keeping a tab's address, and UTERM-003's markers (M2).
- 2026-12-15: Dropped the M1 check that an address from `UNITERM_SOCKET` gets the own-socket check. This review had
  routed it in. It is a new refusal with no failure it guards: connect already refuses another user's socket.
- 2026-12-15: Re-check pass converged. Checks routed to M1: when the address reaches the engine, a pane's address when
  the script folder cannot be made, and the refusal of an installed command from another build.
- 2026-12-15: Review gate: kept all. The user chose the pane folder with the installer note for a tab's command, each
  pane naming its own app's address, and a nested uniterm dropping the parent's pane folder. Those three decisions are
  now the user's. The docs placement stays as the review decided it.
- 2026-12-15: ADR candidate (cuts across the system): a terminal's private state never rides into the next terminal,
  and uniterm names what a pane's programs receive. Declined: CLAUDE.md "Applet Attributes" already states it.
- 2026-12-15: ADR candidate (cuts across the system): a program run from a pane reaches the app that pane belongs to.
  Declined: it shapes only the pane environment, one component.
- 2026-12-15: Accepted after the review gate.
- 2026-12-17: Scheduled as UTERM-079 M1-M2 in queue.md.
- 2026-12-21 (run best guess): Amended the M1 check on a failed script folder. It said the pane still names the
  `<pid>.sock` path the instance would have used. An instance whose home folder is unknown has no folder to name a path
  in, and no command can find an address there either, so it sets no `UNITERM_SOCKET`. The folder-failure case with a
  known home is unchanged.
- 2026-12-21 (run best guess): M2's installer note gives no line for a folder whose path holds a double quote, a
  backslash, a dollar sign, a backtick, a colon, an exclamation mark, or a line break. It asks the user to add the folder
  instead. A pasted line could not keep such a name literal. A colon would split `PATH`, and an exclamation mark
  triggers history expansion when pasted. The user did not choose the character list. A different list changes only
  which folders get the note.

## References

- `spec/bugs/20261206-examples-say-uniterm-run-and-a-tab-has-no-such-command.md`
- UTERM-003: how `uniterm run` reaches the app
