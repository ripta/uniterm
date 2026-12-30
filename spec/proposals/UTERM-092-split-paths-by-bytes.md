# UTERM-092: Split Paths by Bytes

**Status:** draft
**Created:** 2026-12-30
**Updated:** 2026-12-30

## Dependencies

- None.

## Impacts

- UTERM-004 — approvals saved in the policy file record which folders of an approval are links. "A saved approval for a
  marked folder behind a link" below decides how those records read after the change.
- UTERM-087 — the File Explorer already splits by bytes. M3 moves its own code to the shared helper, or leaves it.
  "Where the helper lives" decides.

## ADR Deviations

- None known. The design review checks ADR-06 and ADR-18 for the policy file. See "A saved approval for a marked folder
  behind a link".

## Summary

Every place in uniterm that reads a string as a file path splits it on the slash byte, and tests its first byte, the
way the kernel reads it. Today many places split by Swift characters. A slash followed by a combining mark is one
character there, so a name that starts with such a mark hides the slash before it. Other marks that join their
neighbors hide a slash the same way.

## Motivation

The bug is
[a name that starts with a combining mark hides the slash before it from path checks](../bugs/20261224-a-name-that-starts-with-a-combining-mark-hides-a-slash-from-path-checks.md).
It carries the triage and the critique of 2026-12-28 in full. What they found:

- Run in the VM: with a read scope on the home folder, `ScopedLookupOpen` opened `Documents/<mark>a` and
  `Documents/<mark>d/inner`, where `<mark>` is U+0301. `Documents/plain` was refused. `ProtectedLocations.place` found
  no place for either marked path. So the whole tree under a marked folder in a protected place is open to a program
  whose approved scope holds that place. That breaks the contract in `ProtectedLocations.swift`: a scope of `~`
  reaches everything under it except the protected places.
- Run in the VM: `ConfinedFile`, through a link to `/dev`, answered `leavesVolume` for `dev/nothing` and `missing`
  for `dev/<mark>nothing`. The lookup crossed the mount. That breaks the type's doc comment: the walk stays on the
  folder's volume, and no mount runs. An automount of `/net` by this route is traced, not run.
- Run in the VM: `ConfinedFile.components` took `/<mark>nothing` as relative.
- Traced, not run: `/approved/../<mark>x` counts as inside `/approved` in the text checks of `ControllerDescriptor`.
  By the code, no read or launch follows without a question, since the lookups compare real paths or refuse. The
  approval sheet can still name such a folder.

The class is wider than a leading combining mark. By the critic's probe on 2026-12-30, a zero-width joiner or a
variation selector after the slash also hides it, and so does a name that ends in U+0600, before the slash. The byte
split covers all of them. The probe was not run again in the triage session.

Who meets it: a user who has a file or folder with such a name, and a program that holds an approved read scope. Such
names are rare, and macOS lets any program create one.

The fix is large. A search on 2026-12-30 for `split(separator: "/")`, `hasPrefix("/")`, `hasPrefix(x + "/")`,
`hasSuffix("/")`, `contains("/")`, and `components(separatedBy: "/")` found 41 source files with at least one hit.
Some of those strings are not file paths, such as cookie paths, addresses, and the names of parts in a workbook. The
critique counted about 25 files in over a dozen targets that read a path.

`AppletDirectory` and `DirectoryResolver` already test the first byte, and the File Explorer already splits by
bytes.

## Design Decisions (Settled)

None yet.

## Design Decisions (Open)

### A saved approval for a marked folder behind a link

The policy file saves, for an approved directory, the parts of its path that are links. Its reader tests that each
link is on its directory's path, with `plainComponents` and `hasPrefix(part + "/")`, in `ControllerPolicyFile.swift`.
An entry it cannot read is kept byte for byte, grants nothing, and the rest of the file reads as usual.

`LinkWalk` in `SourceAccess` splits with `plainComponents`, so the walk that records links changes with the splitter.
With the splitter fixed and the reader not, an approval of `/a/link/<mark>b`, where `link` is a link, would record
`/a/link`, and the reader would keep that entry unread. So the writer, the reader, and `LinkedFolders` change in one
milestone. M1 holds all three.

What an earlier build wrote is the open part. By the critic's trace on 2026-12-30, an earlier build cannot write an
entry for a marked folder behind a link. Its walk asks about `link/<mark>b` as one name, the lookup reports the link at
`/a/link`, and `LookupFolderResolver.seen` answers `unchecked`, which records no links. So that approval already asks
again today. An earlier build can write an entry where the marked name is itself the link, or lies above one, and
those stay readable under the byte rule. The only old entries that become unread are those whose directory hides a
`..`. The triage session checked the `LinkWalk` call, the reader's kept entries, and the `unchecked` answer in the code.
It did not trace the whole chain.

Candidates:

1. One byte rule in the reader. An entry it refuses is kept unread, as the reader already keeps one, and the user
   approves again. No format version moves, by the critic's reading of `docs/saved-state.md` and ADR-18.
2. The same, and the reader also accepts an old form and rewrites it on the next save. By the trace above there is no
   old form to accept, and accepting a hidden `..` would act on a path the rule refuses.

The review confirms the trace, and reads ADR-06, before it settles this.

### How names are compared after the split

Swift's `hasPrefix` and `==` take a composed and a decomposed spelling of one name as equal. `HostLaunchScope.allows`
and the policy file's reader rely on that today: an approval written with one spelling of `café` covers a path written
with the other. A comparison of bytes would stop covering it.

Candidates:

1. Split at the slash byte, then compare whole names as each site compares them today. M1 tests both spellings.
2. Compare bytes throughout. An approval that works today for the other spelling would stop working.

### Where the helper lives

One helper splits a path on the slash byte, says whether it is absolute, and says whether one path is another's
prefix at a name boundary. Every site calls it.

Candidates:

1. A new target with no dependencies, as `AtomicFile` and `KeptFile` are, so that every target can call it. The triage
   of 2026-12-28 proposed this.
2. In `SourceAccess`, beside `PathComparison`. It cannot serve every site. `SourceAccess` depends on `FileWatching`,
   where `WatchedChain` is, so `FileWatching` cannot call it. `ScriptWire` does not depend on `SourceAccess` either.
3. `MountPaths.components` in `LookupWire`, which already splits bytes. `FileWatching` would gain a dependency on a
   wire target.

The helper has more than one form. `plainComponents` and `isPlainAbsolute` keep empty names so they can refuse them,
and `ScopedOpen.names` drops them. Both validators also call `dropFirst()` on the path, which removes a mark along
with the slash, so a change to the first-byte test alone would read `/<mark>x` as `/x`.

### Whether a check keeps new sites out

A later change can add `split(separator: "/")` on a path again, and nothing would catch it.

Candidates:

1. No addition. The helper's doc comment says to use it, and review catches a new site.
2. A script beside the other `scripts/check-*.sh`, run by `make check`, that fails on the split and prefix forms
   outside the helper, with a short list of the files whose strings are not paths. This adds scope: a new check and
   its list. The earlier commits fixed three places and left the rest, which is the case for it.

### What the approval sheet shows for a path with `..` before a marked name

`/approved/../<mark>x` reads as inside `/approved` in the text checks today. With the byte split, `plainComponents`
answers nil for it, since it holds a `..`, so `ReadScope` refuses it. `HostLaunchScope` refuses it once
`isPlainAbsolute` changes. That is the critic's reading on 2026-12-30.

Candidates:

1. No change to the sheet. The split alone keeps such a folder off it.
2. The sheet also shows why a folder was refused. This adds scope.

## Risks

- **An approval that works today stops working** — likelihood: low, impact: high. The case is a name spelled composed
  in the approval and decomposed in the path, if names came to be compared as bytes. Mitigation: "How names are
  compared after the split", and M1's test of both spellings.
- **The walk and the reader change apart** — likelihood: medium, impact: high. An approval of a marked folder behind a
  link would then be recorded and never read back. Mitigation: M1 changes `LinkWalk`, the reader, and `LinkedFolders`
  together, with a test that writes such an approval, reads it back, and uses it.
- **A site is missed** — likelihood: medium, impact: medium. The list in the bug file had gaps, and so did this
  proposal's first list. Mitigation: M3 ends with the search run again with every form it names, and each remaining hit
  named as a path or not a path.
- **A string that is not a path changes meaning** — likelihood: low, impact: medium. Cookie paths, addresses, workbook
  part names, and block-list rules also hold slashes. Mitigation: each site is judged by what its string is, and only
  paths move to the helper.
- **`ExecPackageRun.plain` and `PathComparison.plainComponents` change apart** — likelihood: low, impact: high. A start
  folder with a hidden `..` would then drop the driver's whole declared read scope, by the critique's trace.
  Mitigation: both change in M1.

## Milestones

### M1: The helper, and the checks that guard files

**Status:** NOT STARTED

Closes the protected-places hole and the lookup across a mount.

- The helper splits on the slash byte, in a form that keeps empty names and one that drops them. Its tests cover a
  name that starts with U+0301 or U+200D after `..`, after a link, and as the first name of an absolute path, and a
  name that ends in U+0600 before a slash
- A name spelled composed and the same name spelled decomposed compare as "How names are compared after the split"
  decides
- `ProtectedLocations` finds the place of `Documents/<mark>a` and of a file under `Documents/<mark>d`, through
  `plainComponents`, in `PathRelativePartTests`
- With a read scope on the home folder, `ScopedLookupOpen` refuses both of those files, in `ScopedLookupOpenTests`
- `ConfinedFile` answers `leavesVolume` for `dev/<mark>nothing` through a link to `/dev`, and takes `/<mark>nothing`
  as absolute, in `ConfinedFileTests`
- `ExecPackageRun.plain` and `PathComparison.plainComponents` both answer nil for a start folder with `..` before a
  marked name, and the driver's declared read scope survives a start folder with a marked name and no `..`
- `LinkWalk`, the policy file's reader, and `LinkedFolders` use the helper. An approval of a marked folder behind a
  link is written, read back, and still covers that folder
- `HelperImageFolderLookup` judges a name with a slash byte as a name with a slash
- Each of these tests fails before the change

### M2: Approvals and packages

**Status:** NOT STARTED

- `HostLaunchScope.allows`, `isPlainAbsolute`, `isSkipName`, and the rest of `ControllerDescriptor` read paths
  through the helper
- An entry from an earlier build reads as "A saved approval for a marked folder behind a link" decides
- `/approved/../<mark>x` does not count as inside `/approved` in `ControllerDescriptor`

### M3: The remaining sites

**Status:** NOT STARTED

- The viewers' descriptions, `TerminalLinks`, `LayoutRequest`, `ScriptFiles`, `ScriptProtocol`, the script input and
  command files, `WatchedChain`, and the package files read a path through the helper
- So do `ExecDeclaration`, the path form in `AppletCommandSchema`, `DescriptorPath`, `HelperFolderAccess`,
  `SourceLoader`, `OpenedSource`, `ScriptCommandInstaller`, `ScreenshotNaming`, and the three test hooks in `App`
- A viewer on a marked file in a linked folder refreshes when the file changes
- A marked name directly in `/` is taken as absolute wherever a path is read
- The search is run again, with `lastIndex(of: "/")` and literal prefixes such as `"/dev/"` added to its forms, and
  the As built block names each remaining hit as not a path

## Decision Log

- 2026-12-30 (design-critic): the walk that records links, the policy file's reader, and `LinkedFolders` change in M1,
  not M2, since `LinkWalk` changes with the splitter.
- 2026-12-30 (design-critic): an entry the policy file's reader cannot read is kept unread and grants nothing. It does
  not make the file unreadable, so no candidate rests on that.
- 2026-12-30 (design-critic): `SourceAccess` cannot hold the one helper, since `FileWatching` and `ScriptWire` cannot
  call it.
- 2026-12-30 (design-critic): not checked by the critique: the VM runs in the bug file, the count of about 25 files,
  and whether a read or launch can follow from `/approved/../<mark>x`. It read the code and ran two probes of string
  behavior, and ran no package test.

## References

- [The bug file](../bugs/20261224-a-name-that-starts-with-a-combining-mark-hides-a-slash-from-path-checks.md), with the
  probes of 2026-12-28 and the critique of the same day
- `docs/saved-state.md`: what a build keeps when it cannot read saved data
- "Accept a path whose first name starts with a combining mark" and "Move through folders and open files in the File
  Explorer": the commits that fixed `AppletDirectory`, `DirectoryResolver`, and the File Explorer
