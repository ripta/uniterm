# "Power", "permission", and "capability" name one thing in the messages a script author sees

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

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
