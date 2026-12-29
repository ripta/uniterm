# A remembered path-read approval follows a folder that became a link

**Status:** fixed
**Observed:** 2026-12-26
**Validation:** reproduced by tests run on the unfixed code. See "Fixed"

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

A remembered host launch had the same gap. It resolves the approved folder and the requested one at the time of the
launch, so a link that took the approved folder's place led both to the same target. A package driver's remembered
read powers name the real paths, and do not have the gap.

## Repro

A test would trust a controller that reads a folder, replace the folder with a link into a protected place, and
start the controller again.

## Fixed

The user decided on 2026-12-27 that a saved approval records how each folder was reached:

1. Approved through a link: the approval follows the link wherever it leads, with no new question.
2. Approved as a real folder that later becomes a link: uniterm asks once more.
3. Approvals saved before this change: uniterm asks once more, since they do not record which kind they were.

A `path-read` and a `host-launch` scope in `policy.json` now carry `links`: for each folder, the parts of its
written path that were links, taken from the lookup the review sheet was shown with. One record for the whole path
would not do, since a real folder under a linked parent could then become a link with no question. Each part is judged
by itself, in the lookup of the policy, and in a live run when it reads and when it launches. That covers a tab's run,
a run outside a tab, identity and version approvals, a folder below an approved one, and Allow for This Run.
"Remembered Folders and Links" in `docs/scripting.md` has the behavior, and `docs/saved-state.md` has what an older
build makes of the file.

A trust given while part of a path cannot be reached keeps what was recorded of that part. A drive that does not
answer behind an approved link starts the run, which reads nothing there until the drive answers.

Package drivers and input folders compare real paths, and are unchanged.

`LinkedApprovalTests` has the cases, with real links in temporary folders. On the unfixed code, a run was admitted
with no question after a folder it was approved for became a link: for a read scope, a folder below one, a host
launch, a link higher on the path, and Allow for This Run.
