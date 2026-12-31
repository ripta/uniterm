# A layout from a newer build is set aside whole, and the newer build never gets it back

**Status:** open
**Purpose:** the saved layout brings windows and panes back at launch, and a file this build cannot use is kept on disk
instead of overwritten, per `spec/proposals/UTERM-001-foundation.md` lines 345-357 and `docs/saved-state.md` lines
76-87
**Reach:** someone who runs a build from before the version 6 reader after a current one, then the current one again.
No tag exists, so such a build is one they built from an earlier commit
**Estimate:** medium if built; open design decisions: whether this is a bug at all, the form and timing of the offer,
what becomes of the current layout, which copy is offered, and what the version rule should change

## Observed

Found while reworking ADR-06 and ADR-18. A user runs a newer build, then an older one, then the newer one again. When
the newer build's layout file has a version the older build does not know, the older build sets the whole file aside
and starts a default layout. The user sees a notice that names the kept copy.

When the newer build runs again, it reads the layout the older build saved. Its own last layout stays in the kept copy,
which nothing reads back as a layout.

ADR-18 P1 says a build keeps using the saved data it can read. ADR-18 P2 says the newer build finds its data again.
Before version 1, ADR-18 C3 allows this. From version 1 it does not, unless ADR-18 C1 applies to the change that
raised the version.

## Cause

- `LayoutCodec.decode` throws `newerSchema` when the file's version is above the one the build supports
  (`Packages/UnitermKit/Sources/LayoutKit/LayoutCodec.swift`, about lines 385-387).
- `LayoutStore`'s launch read turns any decode error into an unusable layout
  (`Packages/UnitermKit/Sources/LayoutKit/LayoutStore.swift`, about lines 218-226). `commitMoveAside` (line 241) and
  `moveLayoutAside` (line 307) then rename the file to a kept copy.
- No code reads a kept copy back as a layout. `LayoutDescriptionScan` reads kept copies only to list descriptions.
- One version number covers every kind of change, so an older build cannot tell a small addition from a change to the
  structure every pane hangs from. It treats each newer version as the worst case.

## Repro

Save a layout with a build whose layout version is higher than an older build supports. Start the older build, then
the newer build again. Expected under ADR-18 P1 and P2: the older build uses what it can read, and the newer build
finds its layout again. Actual: the older build opens a default layout, and the newer build opens the older build's
layout.

## Fix

It needs design calls:

- Whether a newer build reads its own kept copy back when it finds one. The options are to restore it, to offer it to
  the user, or to leave it as today.
- Whether a small addition to the outer structure should cost an older build the whole layout. The options are to
  raise the version only for changes the panes depend on, which is the direction a new node kind already took, or to
  keep one version and accept the loss under ADR-18 C1.

Both must be settled before uniterm's version 1, when ADR-18 C3 stops covering this. `docs/saved-state.md` describes
today's behavior.

## Chosen fix

Chosen 2026-12-24:

- A newer build that finds its own kept copy offers it to the user. It restores the copy only when the user agrees. This
  is the first call's option to offer it.
- The layout version rises only for a change an older build cannot safely read around. A small addition is kept unread,
  as a new kind of node already is. This is the second call's first option.

## Verification, 2026-12-29

The behavior is as described. A contract says it is intended, so this may not be a bug.

Run in a temporary package test in the VM, then removed: a file at version 7 was set aside as `layout.kept-1.json` with
a notice, byte for byte. The next launch restored the saved default layout, posted no notice, and left the copy unread.
The three existing tests of the move aside passed. Not run: two different builds, or the app's screen. The test stood
in for the newer build's return with a second launch of the current build.

### Is it a bug?

Contracts that support today's behavior:

- ADR-18 C3 relaxes P1 and P2 before version 1.
- UTERM-001, "What layout persistence restores, and in what format": a downgrade then an upgrade loses the newer
  layout. "This is accepted. The kept-aside file stays on disk for manual recovery."
- UTERM-071, "The version moves only for a change an older reader cannot keep unread", decided by the user on
  2026-12-08: a build that finds a newer version still moves the file aside. That review turned down an offer to
  restore the copy as an addition.
- `docs/saved-state.md`, "When the Whole File Is Set Aside", describes it.

No data is destroyed, and the notice names the copy. No tag or GitHub release exists, and no build writes a version
above 6. Today it is reachable by running a build from before the version 6 reader after a current one.

The case for a bug: UTERM-071 records this as a departure from ADR-18 P1 with no carve-out, and C3 ends at version 1.
The offer must also be in the newer build before anyone needs it. That is a reason to settle it before version 1, not
a broken contract today.

"Chosen fix" above asks for a change after all of these were written. It adds a feature. Closing this bug as by design
would drop it, so that call is the user's.

### On the two calls

- One version number does not make every addition cost the layout. Since version 6 a new node kind, a new top-level
  member, and a change inside a control or a controller record need no bump. So the second chosen call is in force for
  those.
- It is not in force for a member added to a window, pane, split, group, child entry, frame, or description wrapper.
  Without a bump, a version 6 reader would keep that object unread as a stand-in. Whether "a small addition" means
  these is open. Keeping only the new member unread and using the rest would break ADR-18 P4.
- The offer needs a design. Open points: its form on screen, what a refusal does, when it is asked again, what happens
  to the current layout, which of several numbered copies is offered, and how to tell a copy set aside for its version
  from one set aside at the crash bound, since the name does not say.

## Triage, 2026-12-30

It still reproduces by trace. `LayoutKit`, its tests, `docs/saved-state.md`, and ADR-18 are unchanged since the
verification above, so its repro was not run again.

The contract that says the behavior is intended:

- `spec/proposals/UTERM-001-foundation.md` lines 355 and 368-370.
- `spec/proposals/UTERM-071-the-layout-file-keeps-windows-and-nodes-it-cannot-read.md` lines 108-111, with the restore
  offer turned down at lines 125-127.
- `spec/adr/ADR-18-saved-data-across-builds.md` lines 41-44, C3.
- `docs/saved-state.md` lines 89-93.
- `testANewerFileIsKeptAside` and `testANewerFileWithAGroupRecordIsKeptAsideByteForByte` in
  `Packages/UnitermKit/Tests/LayoutKitTests/LayoutStoreTests.swift`, lines 190-218.

Whether "Chosen fix" above replaces that contract before version 1 is the user's call.
