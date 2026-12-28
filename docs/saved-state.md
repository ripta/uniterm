# Saved State

This page says how uniterm saves state and reads it back across builds. Two ADRs set the rules. ADR-06 says each
part of saved state has one owner. ADR-18 says what a build does with saved data it cannot read. This page says how
the code follows them today.

Read it before changing what uniterm or an applet saves.

## The Layout File

The layout file is `layout.json` in `~/Library/Application Support/uniterm/`. `LayoutStore` owns the file, and
`LayoutCodec` reads and writes its JSON. Both are in `Packages/UnitermKit/Sources/LayoutKit`.

The file has two layers, and each has one owner, per ADR-06 P1.

- **The structure.** uniterm owns it. It is the top level, the windows, each window's pane tree, and the wrapper
  around each pane's description. The top level is `{"version": 6, "windows": [...]}`.
- **The description.** An applet's saved state, as `AppletDescription` in `AppletKit/AppletDescription.swift`. Its
  wrapper is `{"type", "version", "payload"}`. The applet named by `type` owns the payload and its version.

uniterm carries a payload without looking inside it. An applet never reads the tree around it.

One running instance holds the lock on the folder and writes the file. A second instance never writes it. Each write
goes to a temp file and then replaces the layout, so a crash leaves the old file or the new one.

## The Structure's Version

`LayoutCodec.currentVersion` is the version this build writes. It is an internal version.

A window, a split, a group, a pane, a frame, a split's child entry, and a description's wrapper each have a fixed
list of members in `LayoutCodec.knownMembers`. The version pins those lists.

Bump the version for a change that a reader at the earlier version cannot keep unread:

- a member added to one of the objects in `knownMembers`
- an existing kind or value that changes meaning
- a new valid range for a value the reader repairs or leaves out, such as a split weight or a node ID
- a change to the top-level `version` or `windows`
- a new node kind that is not valid wherever a pane is

Nothing else bumps it. These changes need no bump, because an older build keeps each one unread:

- a new node kind that is valid wherever a pane is
- a new top-level member
- a change inside a pane's `control` or a group's `controller` record, which are entries of their own

A bump adds one step to `LayoutMigrations.standard`, and a line to its doc comment that says why the version moved.
A reader upgrades an older file one version at a time. A step never reads or changes a description. The steps so
far copy the `windows` bytes under the new version number.

## What the Reader Keeps Unread

The reader keeps a part it cannot read as its exact bytes, and a save writes the bytes back in the same slot. That
is ADR-18 P2. The unit kept is always a whole entry, per ADR-18 P4. A member this build does not know makes its
whole object unread. The reader never drops the member and uses the rest.

| What cannot be read | What is kept | What the user sees |
|---------------------|--------------|--------------------|
| A description: unknown type, newer version, damaged, or extra wrapper member | The description | A placeholder pane |
| A node: unknown kind, unknown member, or damaged | The node and all under it | A stand-in pane |
| A group that names a pane inside a kept node | The group | A stand-in pane |
| A window: unknown member, or no tree | The window | A stand-in window |
| A pane's `control`, or a group's `controller` record | That entry | The pane or group, without it |
| A top-level member | The member | Nothing |

The rest of the file reads as usual, per ADR-18 P1. Nothing in kept bytes is acted on, per ADR-18 P3. An unread
control reads as disconnected with no exec declaration. An unread record names no controller.

The placeholder and the stand-in say the pane could not be restored and that it is kept as it was, per ADR-18 P5.
The user can close one. That removes its bytes from the layout, as closing any pane does, and undo close brings
them back.

A few values are repaired, not kept: a split weight that is not a positive number, a frame that is not usable, and
a focused pane that names no pane.

## When the Whole File Is Set Aside

The launch sets the whole file aside and starts a default layout in these cases:

- the file is not JSON, or has no integer `version` or no `windows` list
- the `version` is newer than `LayoutCodec.currentVersion`
- the `version` is below 1, or has no upgrade step
- three launches in a row ended before they finished

The file is renamed to `layout.kept-N.json` in the same folder, by `KeptCopies` in `AtomicFile/KeptCopies.swift`.
The copies are numbered. None replaces another, and no build deletes one. A notice tells the user the name of the
copy. When the file cannot be moved, it stays where it is and this run saves nothing.

No build reads a kept copy back as a layout. So after a newer version is set aside:

1. The older build starts a default layout and saves it as `layout.json`.
2. The newer build runs again, reads that file, and upgrades it.
3. The newer build's last layout stays in its `layout.kept-N.json` copy. The user gets it back only by hand.

The readable windows of the newer file are not used. ADR-18 P1 allows that only under a carve-out. C1 covers a
change where the readable parts depend on the unreadable one. C3 covers every other bump before uniterm's version 1.
So a structure bump costs more than a description bump. Prefer a change that needs no bump.

## What an Applet Author Does

An applet's description type declares its type ID and the newest version it reads. The applet's restore step
checks both. `FileExplorerApplet/FileExplorerDescription.swift` is a short example.

- Throw `AppletRestoreError.newerVersion` for a version above the newest this build reads. Throw `.corrupt` for a
  payload that fails a check. The window then shows a placeholder and keeps the description's bytes.
- Never restore a payload in part. `Codable` drops a key it does not know. A newer payload read that way is saved
  without the key, and acted on with a meaning its writer did not give it.
- Bump the applet's version for any payload change that an older build cannot read back and write unchanged. An
  added field is such a change, even when the newer reader treats it as optional.
- Read every older version the applet ever wrote, and upgrade it in the restore step. uniterm does not do it for the
  applet. The next save writes the description the applet returns from `describe()`.
- Write the lowest version that holds what the pane says, when that is cheap. The viewers write version 1 for a pane
  with one tab and version 2 for several, so an older build still restores the common case.
- A new applet type needs no structure bump. An older build shows a placeholder for it.
- Keep a description inert. It names what to open and never runs a program, per ADR-03.
- Files an applet keeps beside the layout are its own. A tidy of them asks `LayoutDescriptionScan` which
  descriptions the layout and every kept copy still hold, and removes nothing when the scan is incomplete.

## Other Stores

These stores read each entry alone. An entry a build cannot read is kept byte for byte, written back unchanged, and
grants nothing. The reader is strict within an entry, so no entry is read in part.

- **Controller policy file.** `policy.json`, in `ControllerTrust/ControllerPolicyFile.swift` and
  `ControllerTrustStore.swift`. It holds every remembered approval. A file whose entries cannot be told apart is
  set aside as `policy.kept-N.json`. A file in a newer format, or over the 4 MiB bound, is left untouched, and this
  build neither trusts nor writes it. The Controllers window shows a count of approvals this build cannot read.
  A `path-read`, `host-launch`, or `input-folder` scope may carry `links`, which lists for each directory the parts of
  its path that were links when it was approved. Each part is written as the path up to and including it, and an empty
  list says that there was none. It came without a new format. A scope with no record is written without it, byte for
  byte as before, and this build asks once before it uses that directory. A newer approval keeps the parts recorded
  before that its own lookup never reached, such as those on a drive that was not mounted. A build that does not know
  the member keeps such an entry and grants nothing from it, so it asks again and loses nothing. A Trust there adds
  its own entry beside the kept one.
- **Interpreter bindings.** `interpreters.json`, in `ControllerTrust/InterpreterBindingStore.swift`. A file this
  build cannot use is never moved and never written. A pick then lasts one run. The Controllers window shows a count
  of unread bindings.
- **Browser HSTS list.** `hsts.json`, in `BrowserModel/HSTSFile.swift` and `HSTSStore.swift`. A member this build
  does not know is written back as read. A newer version is never written over, and changes then stay in memory. A
  file that is not JSON is set aside. The user can only erase this store whole, so it shows no sign of unread
  entries. Clear Website Data removes unread entries and kept copies too, per ADR-18 C2.

A new store follows the same shape: entries a reader can tell apart, a strict read of each one, and kept bytes
written back. `KeptCopies` sets a file aside, and `AtomicFile` writes one.

## References

- [ADR-06](../spec/adr/ADR-06-saved-state-ownership.md): saved state ownership
- [ADR-18](../spec/adr/ADR-18-saved-data-across-builds.md): saved data across builds
- ADR-03: restored state never runs a program
- UTERM-001, "What layout persistence restores, and in what format"
- UTERM-071: the reader that keeps a node it cannot read
- UTERM-067: the trust stores keep what they cannot read
- [Glossary](glossary.md): window, pane, group, applet, internal version
