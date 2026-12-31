# "Power", "permission", and "capability" name one thing in the messages a script author sees

**Status:** open
**Estimate:** large; it changes script-facing text across several modules. Open: whether the names an author types follow
the words. The word for a power and the word for a build feature have a recorded choice whose maker is not confirmed.
**Observed:** 2026-12-24
**Purpose:** the refusals and help text tell a script author what a program must declare and what the user must allow,
in one word per thing (`spec/adr/ADR-17-interface-consistency.md`, P3, lines 38-40; `docs/interface-guidelines.md`,
lines 109-111).
**Reach:** a script author reading the `uniterm run` help (`ScriptRuntime/ScriptHelperMain.swift`, lines 92-97) or
meeting a refusal such as a capture without the power (`WindowKit/WindowScripting.swift`, line 1667), and a REPL user
opening "Restart REPL with Capabilities" (`ReplApplet/ReplCommands.swift`, line 22).

## Observed

Found by a survey of the interfaces uniterm offers to scripts and programs against ADR-17, principle P3. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted. P3 says one thing keeps one name and is
handled the same way throughout those interfaces.

A program declares what it needs, and the user allows it. The messages an author reads call that thing a power, a
permission, and a capability:

- A refusal to open a file says "This program holds no path-read power, so it cannot open files."
- A refusal of an applet command says "the ... command needs the ... permission. The controller must declare it, and
  the user must have approved it".
- The help for `uniterm run` says a file "declares the powers it needs", and in the next paragraph that "Each --allow
  must name a capability the declaration lists." The form that declares them is `(declare-permissions ...)`.

"Capability" also names a second thing: a feature that a build of an applet has. `browser/capabilities` "Returns the
capabilities this build of the browser has". A command refused for it says it "needs the ... capability, which this
build of the applet does not have".

An author cannot tell from a message whether two words mean two things. "Capability" in the `run` help is what the
user allows. "Capability" in a refused command is what the build has.

## Cause

Paths are under `Packages/UnitermKit/Sources/`.

- `WindowKit/WindowScripting.swift`, lines 1264-1265: "This program holds no path-read power, so it cannot open
  files. A script file declares {:kind :path-read :directories [...]}, and the user must allow it."
- `AppletKit/ControlDispatcher.swift`, lines 564-565: "the ... command needs the ... permission. The
  controller must declare it, and the user must have approved it". The gaps hold the command and the permission.
- `ScriptRuntime/ScriptHelperMain.swift`, lines 92-97: "Each --allow must name a capability the package's
  controller.json declares.", then "A file whose first form is (declare-permissions ...) declares the powers it
  needs.", then "Each --allow must name a capability the declaration lists."
- `CJanet/uniterm_janet.c`, line 3067: "this controller's permissions do not show ... events", with the
  event kind in the gap.
- `CJanet/uniterm_janet.c`, lines 2972-2975: `browser/capabilities` "Returns the capabilities this build of the
  browser has, as a struct keyed by capability".
- `AppletKit/ControlDispatcher.swift`, lines 577-578: "the ... command needs the ... capability, which this build
  of the applet does not have".

## Repro

Read the help text for `run` in `ScriptRuntime/ScriptHelperMain.swift`, lines 95-97.

Expected: one word for what the file declares and `--allow` names.

Actual: "powers" in the first sentence, "capability" in the third, and "permissions" in the form's own name.

## Fix

No fix has been chosen. It needs these design calls:

- Which word names what a program declares and the user allows. The options are "power", "permission", or
  "capability".
- Whether the names an author types follow the word. `declare-permissions` is one such name. The options are to
  rename them, or to change the prose alone.
- What names a feature a build has, if "capability" wins the first call. The options are a new word for the feature,
  or "capability" for the feature and another word for the first call.

The scripting and driver interfaces are external wires at version 0. Under ADR-13, carve-out C1, a rename may land
in place, without a new version.

## Chosen fix

Chosen 2026-12-24: the messages use the one word that uniterm's own screens show the user for this thing.

The screens do not use one word today. They use three, so the word is still to be chosen. Paths are under
`Packages/UnitermKit/Sources/WindowKit/`.

"Power" is the most common:

- `ControllersWindowController.swift`, line 102: the table's column is titled "Powers". Lines 558, 589, and 594 show
  "Powers:" and "Powers it asked for:".
- `LaunchApprovalText.swift`, lines 85-89: "Declared powers: none" and "Declared powers. The driver may ask for these."
  Line 106 says "Trust This Version remembers the declared powers".
- `ControllerReviewText.swift`, lines 474-475: "each later use of a power asks again" and "gives this run these powers
  until it ends".

"Permission" names the window, and shows in two more places:

- `ControllersWindowController.swift`, line 57: the window's title is "Controllers & Permissions".
  `Commands/StandardCommands.swift`, lines 232-233, gives the command and the menu item the same title.
- `PendingRequestsWindowController.swift`, line 142: the heading ends "and permissions programs asked for:".
- `ControllerReviewText.swift`, lines 531-532: "A program that declares its permissions with the declaration message is
  reviewable."

"Capability" shows once:

- `ControllerReviewText.swift`, line 523: the review of an undeclared script file shows "no --allow capabilities".

The first design call is settled, for the screens and the messages alike:

- A power is one kind of thing a program may do. "Power" is the word for it.
- A permission is the user's approval of a power. "Permission" is the word for that, and the window keeps its title
  "Controllers & Permissions".
- "Capability" is kept only for a browser feature. Where it names a power today, it becomes "power".
- Each string that uses one of the words for the other's meaning changes to match.

## Is it a bug?

Yes. ADR-17 P3 says one thing keeps one name in every interface. `docs/glossary.md`, lines 41-45, and
`docs/interface-guidelines.md`, lines 110-111, say what each of the three words means. The guideline says none of them
stands in for another. Script authors hit this in `uniterm run` help and in refusals. REPL users hit it in "Restart
REPL with Capabilities". The harm is confusion only. Nothing crashes and no data is lost.

The case for harmless: "capability" is Janet's own word for a sandbox entry, and other systems say "permission" for a
declared power. It fails because the glossary says a capability never means a power.

## Triage 2026-12-29

The wrong wording is still in the code. `ScriptInputKindTests`, `ScriptFileOpenTests`, and
`ControllersWindowTests` passed in the VM, 64 tests. Among them, one asserts "needs the input-file permission" and one
asserts "no --allow capabilities". The other strings were read in the code, not run.

Some examples above use their word correctly and need no change:

- "holds no path-read power". A power is what a program holds, in the sense ADR-14 P8 uses.
- `browser/capabilities` and "needs the ... capability, which this build ... does not have". Both mean a browser
  feature.
- "this controller's permissions do not show ... events". It can be read as the user's approvals.

More places use the wrong word than the Cause section lists. Paths are under `Packages/UnitermKit/Sources/`.

- "Permission" for a power: `CJanet/uniterm_janet.c` 301, 2620, 2636, 2668-2681, and 2712;
  `WindowKit/WindowScripting.swift` 1670; `WindowKit/LayoutRequest.swift` 54;
  `ScriptHost/ScriptMenuBarCalls.swift` 74; `ScriptHost/ScriptDirect.swift` 41;
  `ControllerPackage/ControllerPermissionReader.swift`, its refusals about a "permission kind".
- "Capability" for a power, meaning a Janet sandbox entry: `ScriptRuntime/ScriptCapabilities.swift` 15-19;
  `ScriptRuntime/ScriptReplMain.swift` 50; `ScriptHost/ScriptFiles.swift` 363; `ScriptHost/ScriptDirect.swift` 118;
  `ControllerPackage/PackageManifest.swift` 111; `ControllerTrust/ControllerPolicy.swift` 513 ("Janet capability");
  `ReplApplet/ReplApplet.swift` 355-358 and `ReplApplet/ReplCommands.swift` 22.
- `docs/scripting.md` uses "permission" for a power too, such as in the capture and browser sections.

This list comes from a text search. A fix reads every hit again.

## Open decision

Do the names an author types or a program reads follow the words? The recorded choice settles the messages, not these:

- `declare-permissions`, and the `permissions` key of a declaration and of `controller.json`.
- `{:kind :capability}`, which names a Janet sandbox entry. It is also stored in `policy.json`, so renaming it there
  touches saved approvals.
- The REPL command name `restart-with-capabilities`.

The options are to change the prose alone, or to rename these too. Renaming meets P3 in full. It breaks every
existing script and package, which ADR-13 C1 allows for a version 0 wire. Saved approvals follow
`docs/saved-state.md`. `permission-missing` can stay either way, since it can mean a missing approval.

A fix also retitles the REPL menu item, which the recorded choice implies and does not mention.

## Triage 2026-12-30

Still a bug by a reading of the code. Nothing was built or run. The `run` help, the refusals, and the REPL menu title
still use the words as described above. Some lines have moved since the Cause section was written:

- The path-read refusal is at `WindowKit/WindowScripting.swift`, line 1340, and the capture refusal at line 1667.
- "no --allow capabilities" is at `WindowKit/ControllerReviewText.swift`, line 619.

The "Chosen fix" section is recorded. It cites no answer from the user, and who made it is not confirmed. The glossary
and interface guideline entries that say what the three words mean were committed on 2026-12-24 and cite no answer
either. No ADR or Decision Log entry found here picks the words. ADR-14 P8 uses "power" for a kind of effect, and does
not rule on the messages.

So three design calls are not settled:

- Which word names what a program declares and the user allows. Recorded choice: "power" for the thing declared, and
  "permission" for the user's approval of it.
- Whether the names an author types follow the words. No choice is recorded. See "Open decision".
- What names a feature a build has. Recorded choice: "capability" stays for a browser feature only.

## Critique 2026-12-30

A second reading upheld the report. It corrects one line of the triage above.

The triage says no choice is recorded on whether the names an author types follow the words. One is. The Decision Log
of `spec/proposals/UTERM-021-declared-script-permissions.md`, lines 672-674, dated 2026-11-13, says the user chose
`declare-permissions` and `controller.json`'s vocabulary. It predates the word definitions of 2026-12-24. So a rename of
either overrides a decision recorded as the user's, and the question to the user says so.

The fix is more than a medium one. It spans several modules, the C shim, and the docs. A rename also reaches
`controller.json` and `policy.json`.

The REPL menu title is recorded as built in `spec/proposals/UTERM-004-control-and-trust.md`, line 753. That is no
decision on the word. A new title breaks a remap made in App Shortcuts under the old one, which ADR-17 names under
Consequences.

Tests that assert the present wording, and change with it:

- `WindowKitTests/ControllersWindowTests.swift`, line 354
- `ScriptRuntimeTests/ScriptInputKindTests.swift`, line 353
- `ScriptRuntimeTests/ScriptInputFileTests.swift`, line 449
- `ScriptHostTests/ControllerRunTests.swift`, line 235
- `ScriptHostTests/ScriptLintCommandTests.swift`, line 110
- `ControllerPackageTests/ControllerDescriptorTests.swift`, line 215
- `UITests/ReplCapabilityUITests.swift`, line 60

Strings the lists above leave out, which say "permission" where a power seems meant:

- `BrowserApplet/BrowserApplet+Remote.swift`, lines 262, 287, and 562
- `BrowserApplet/BrowserEventHub.swift`, line 280

The capture refusal sits at lines 1666-1668 of `WindowKit/WindowScripting.swift`, thrown from lines 1677 and 1692.
