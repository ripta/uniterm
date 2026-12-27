# A remembered path-read approval follows a folder that became a link

**Status:** open
**Observed:** 2026-12-26
**Validation:** traced through the code, not run

## Observed

A controller declares a read scope on a folder, such as one inside a cloned repository. The user trusts it, and the
approval is remembered. The folder later becomes a link to another place, such as `~/Documents`, for example after a
pull. The next run is admitted without a question, and it can read where the link leads.

The code on the base of this work behaves the same way.

## Cause

A controller's remembered path-read approval is compared by the path as written. See `lookUp` in
`Packages/UnitermKit/Sources/ScriptHost/ScriptControllers.swift`, where `uncovered` judges the requested folders, and
`ReadScope.isCovered(by:protected:)`. The written path has not changed, so the approval covers it.

The reads then resolve the folder, in `Packages/UnitermKit/Sources/WindowKit/ScopedLookupOpen.swift`. A scope's own
root may lie in a protected place, since only places strictly inside a root are left out. So the reads reach the target
of the link.

A remembered host launch compares real paths. A package driver's remembered read powers do too.

## Repro

Not run. A test would trust a controller that reads a folder, replace the folder with a link into a protected place, and
start the controller again.

## Fix

The choice is the user's. It changes what a saved approval means.

The user set one requirement on 2026-12-27: an approval given through a link keeps working when the link later leads
elsewhere. The first two choices below break that as they are written, since both ask again when a link moves.

- Compare real paths, and save real paths from now on. A saved approval of a folder that was already reached through a
  link stops matching, and asks once more. A link that moves later asks again.
- Save both the written and the real path, and ask again when either differs. Old approvals hold no real path, so each
  one asks once more, or is trusted as before until it is saved again. It needs a new field in the saved policy.
- Ask again only when the real path lies in a protected place that the approved path does not. A link to any other
  folder still moves the approval.
- Keep the behavior and say so in the review and in `docs/scripting.md`. Nothing asks again, and a repository the user
  trusts once can widen what its controller reads.
