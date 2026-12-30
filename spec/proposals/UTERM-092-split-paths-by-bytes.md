# UTERM-092: Split Paths by Bytes

**Status:** implemented
**Created:** 2026-12-30
**Updated:** 2026-12-30

## Dependencies

- None.

## Impacts

- UTERM-004 — approvals saved in the policy file record which folders of an approval are links. "A saved approval for
  a marked folder behind a link" below decides how those records read after the change.
- UTERM-087 — the File Explorer already splits by bytes. M3 moves its split to the shared helper. See "Where the helper
  lives".

## ADR Deviations

- None.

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
- Traced, not run: a script's input file named `~/notes/<mark>deck.md` asks for the home folder and not for `~/notes`,
  since `InputFile.parent` cuts the path at the last slash it sees. The approval sheet names the folder it would grant.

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

### Where the helper lives

One helper splits a path on the slash byte and says whether it is absolute. Every site that reads a string as a path
calls it.

A new target, `PathNames`, holds it. It has no dependencies, as `KeptFile` has none, so every target can call
it. It is a library product too, since the test hooks in `App` read paths. It works on any run of bytes, with a
form for `String` on top, and has a form that keeps empty names and one that drops them.

The code that already splits a path correctly calls it as well: `MountPaths.components`, `LookupDriveKey.shownName`,
`FolderPath.components` in the File Explorer, `TargetLocks` in `AtomicFile`, and the first-byte tests in
`DirectoryResolver` and `AppletDirectory`. Otherwise the package would keep several splitters beside the shared one.

The other places were weaker. `FileWatching` cannot call `SourceAccess`, which depends on it, so it would keep a split
of its own. `LookupWire` would make file watching and the script wire depend on the lookup wire for string work. Apple's
`FilePath` splits by bytes, but it cuts a string at a NUL byte and hides repeated slashes, so a site that forgets to
test for them would judge another path.

**Decided by:** proposal-reviewer (autonomous), 2026-12-30

### How names are compared after the split

A path is split at the slash byte, and whole names are then compared as each site compares them today. Swift takes a
composed and a decomposed spelling of one name as equal, so an approval written with one spelling of `café` keeps
covering the other.

A site that tests a text prefix to decide access calls `PathComparison.isInside` on lists of names instead, with
`PathComparison.exact`, which matches names as `String` equality does. Those are `HostLaunchScope.allows`, the policy
file's reader, `LinkedFolders`, and `ProtectedLocations.adding`. The File Explorer goes on comparing bytes, as it does
now.

A comparison of bytes everywhere would end approvals that work today. It would also open protected places: a scope of
the home folder leaves out `Documents` by a comparison that ignores case, and `~/documents` would no longer match it.

**Decided by:** proposal-reviewer (autonomous), 2026-12-30

### A saved approval for a marked folder behind a link

The policy file's reader uses the byte rule alone. No format version moves. `LinkWalk`, the reader, and `LinkedFolders`
change in one milestone, since the walk that records links changes with the splitter.

An entry the reader refuses is kept byte for byte and grants nothing, per ADR-18 P2 and P3. An entry is a whole
approval, so the user is asked again for everything it held. The Controllers window counts it as one this build cannot
read, and this build cannot revoke it.

No earlier build wrote a link record that this rule would lose. For `/a/link/<mark>b`, where `link` is a link, the
earlier walk asked about `link/<mark>b` as one name. The lookup reported the link at `/a/link`, which was not the path
asked about, so `LookupFolderResolver.seen` answered `unchecked` and no links were recorded. Such an approval reads as
before, asks once, and is then recorded.

The old entries that become unread are those whose path hides a `..`, a `.`, an empty name, or a trailing slash. The
rule exists to refuse them, so no reader for an old form is added.

The interpreter bindings in `interpreters.json` read their paths by the same rule, through `isPlainAbsolute`. A binding
whose path hides a `..` is kept byte for byte and not used, and the user picks an interpreter again. An earlier build
then reads the new pick, which is written before the kept entry.

An earlier build that meets the new record of `/a/link` for `/a/link/<mark>b` cannot read that entry. It keeps the
bytes, grants nothing, and asks again.

**Decided by:** proposal-reviewer (autonomous), 2026-12-30

### What the approval sheet shows for a path with `..` before a marked name

The sheet does not change. After the split, `ReadScope`, `InputFolder.validate`, and `HostLaunchScope` each refuse
`/approved/../<mark>x`, so it cannot reach the sheet as a folder inside the approved one. The error they give already
says that a path may have no `..`.

`isPlainAbsolute` in `HostLaunchScope` is the rule of `PathComparison.plainComponents` written a second time, with the
same byte limit. In M1 it becomes a call to that function, so the two cannot differ.

**Decided by:** proposal-reviewer (autonomous), 2026-12-30

### Whether a check keeps new sites out

A script beside the other `scripts/check-*.sh` fails when code outside the helper splits or tests text at a slash by
characters. It has a self-test, and `make check` runs it, so CI does too. M3 adds it, since it would fail on every site
that is not yet converted.

- It catches the split, prefix, suffix, contains, and index forms with a slash literal. It also catches a literal that
  only holds a slash, such as `"/dev/"`, a prefix put in a variable first, an interpolated `"\(folder)/"`, and a
  closure that compares with `"/"`
- An exemption names one expression and gives its reason, such as a cookie path. It never names a whole file, so a later
  path test in the same file is still caught. An exemption that matches nothing fails the check
- Its header says what a scan of text cannot see

This adds scope: the script, its self-test, a `make check` entry, and the exemptions. Nothing catches a new site today.
After the bug was filed on 2026-12-24, "Watch viewers' files through the lookup helpers", "Remember which folders of an
approval are links", and "Let driver and input folder approvals follow links" each added one.

A type for paths would not replace the check. Paths arrive as text from JSON, the script wire, and the environment, and
are tested before a typed value exists.

**Decided by:** user, 2026-12-30

## Design Decisions (Open)

None.

## Risks

- **An approval that works today stops working** — likelihood: low, impact: high. The case is a name spelled composed
  in the approval and decomposed in the path, if names came to be compared as bytes. Mitigation: names are compared as
  they are today, and M1 tests both spellings.
- **The walk and the reader change apart** — likelihood: medium, impact: high. An approval of a marked folder behind a
  link would then be recorded and never read back. Mitigation: M1 changes `LinkWalk`, the reader, and `LinkedFolders`
  together, with a test that writes such an approval, reads it back, and uses it.
- **A site is missed** — likelihood: medium, impact: medium. The list in the bug file had gaps, and so did this
  proposal's first list. Mitigation: M3's check script finds every remaining site by its form, and each exemption says why
  its expression reads no path by characters. Amended 2026-12-30; see Decision Log.
- **A string that is not a path changes meaning** — likelihood: low, impact: medium. Cookie paths, addresses, workbook
  part names, and block-list rules also hold slashes. Mitigation: each site is judged by what its string is, and only
  paths move to the helper.
- **`ExecPackageRun.plain` and `PathComparison.plainComponents` change apart** — likelihood: low, impact: high. A start
  folder with a hidden `..` would then drop the driver's whole declared read scope, by the critique's trace.
  Mitigation: both change in M1.
- **The check script is worked around** — likelihood: medium, impact: low. A scan of text cannot tell a path from a cookie
  path, so an author may add an exemption by habit. Mitigation: each exemption names one expression and its reason, which
  a review sees.
- **An approval that hides a `..`, a `.`, or an empty name stops being read** — likelihood: low, impact: low. The user is
  asked again for all it held. Only an earlier build reads the entry, so this build and later ones keep it, and the
  Controllers window goes on counting it. Accepted: the rule exists to refuse such a path, and ADR-18 P2 keeps the entry.

## Milestones

### M1: The helper, and the checks that guard files

**Status:** DONE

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
- `LinkWalk`, the policy file's reader, and both prefix tests in `LinkedFolders` compare lists of names. An approval of
  a marked folder behind a link is written, read back, and still covers that folder
- The policy file's reader still refuses a link recorded as `/`
- An entry whose path hides a `..` is kept byte for byte, grants nothing, and is written back unchanged
- `HostLaunchScope` refuses `/approved/../<mark>x`, and `allows` covers `/approved/<mark>x` and both spellings of a name
- A script's input file with a marked name asks for its own parent folder, as written and as resolved, and `input-name`
  is the bare name
- An interpreter binding whose path hides a `..` is kept unchanged, is not used, and does not block a new pick
- `HelperImageFolderLookup` judges a name with a slash byte as a name with a slash
- Each test of a marked name fails before the change. The tests of both spellings and of a link recorded as `/` pass
  before and after it

**As built:**

- Each test of a marked name failed on the unfixed code, in the VM. The tests of both spellings and of a link recorded as
  `/` passed there and after the change. The tests of `PathNames` itself could not run there, since the target was new.
- Where a comparison of names replaced a test of a text prefix, an empty list of names would hold everything. Three
  places keep what they did before. The policy file's reader refuses a link recorded as `/`. A folder is below an
  approved one only when it has more names. A home folder that resolves to `/` adds no protected place.
- The input file of a script is read through the helper everywhere but its test for `/dev`, which M3 keeps.

### M2: Packages

**Status:** DONE

- `isSkipName`, the packaged paths, and the rest of `ControllerDescriptor` read paths through the helper
- `PackageFiles` and `SnapshotWriter` open a packaged path one name at a time, split by the helper
- `MachOLoadCheck` reads every load path through the helper. It refuses a system load path with a `..` before a marked
  name, and one that climbs out of the package that way. A marked name inside the package or a system folder is read
  as any other name. Amended 2026-12-30; see Decision Log.

**As built:**

- A packaged path is ASCII, and only the tests reach `PackageFiles` or `SnapshotWriter` with a marked one. Their tests
  show the rule. No hole that a package could use was closed there.
- A load path comes from the package's own binary, so `MachOLoadCheck` is where a package meets the change. Before it,
  the check accepted `@loader_path/../../<mark>x` and `@executable_path/../../<mark>x`, which leave the package. It
  also accepted `/usr/lib/../<mark>x` and `/System/Library/../<mark>x`, which leave the system folders. The tests build
  the load commands. No library was loaded through any of these paths.
- Some load paths go from refused to accepted, each one inside the package or a system folder by the kernel's reading.
  They are a search path `@loader_path/<mark>x` or `@executable_path/<mark>x`, a library `@rpath/<mark>x`, and a path
  under `/usr/lib/<mark>x` or `/System/Library/<mark>x`. A marked library still cannot be a packaged file.
- `PackageFiles` and `SnapshotWriter` refuse a path that holds no name. Each ended the process on one before. No caller
  passes such a path, and the tests of it were added after the run on the unfixed code, so they pin the fix.
- A skip name with a slash beside a mark is now refused. It matched no folder before, since the walk compares one name
  at a time.

### M3: The remaining sites

**Status:** DONE

- The viewers' descriptions, `TerminalLinks`, `LayoutRequest`, `ScriptFiles`, `ScriptProtocol`, the script
  command files, the rest of the script input file, and `WatchedChain` read a path through the helper
- So do `ExecDeclaration`, the path form in `AppletCommandSchema`, `DescriptorPath`, `HelperFolderAccess`,
  `SourceLoader`, `OpenedSource`, `ScriptCommandInstaller`, `ScreenshotNaming`, and the test hooks in `App`. Amended
  2026-12-30; see Decision Log.
- `MountPaths`, `LookupDriveKey`, `FolderPath`, `TargetLocks`, `DirectoryResolver`, and `AppletDirectory` call the helper,
  and their tests pass unchanged
- A viewer on a marked file in a linked folder refreshes when the file changes
- A marked name directly in `/` is taken as absolute wherever a path is read
- `make check` runs the new script. Its self-test rejects each form that "Whether a check keeps new sites out" names, and
  rejects an exemption that matches nothing
- The script passes on the finished tree, and each exemption says why its expression reads no path by characters.
  Amended 2026-12-30; see Decision Log.

**As built:**

- Each test of a marked name failed on the unfixed code, in the VM, for the bug's reason. The tests of the sites that
  already split by bytes pass unchanged.
- No test fails before the change for the helper beside the command that asks whether it runs from a bundle, since no
  path moves between accepted and refused there. The test hooks in `App` have no unit tests. The UI tests run them with
  unmarked paths only.
- A member name with a hidden slash was already refused by the helper's own check of the folder, which called the
  folder replaced. It is now called missing. A viewer's remembered image name with a hidden slash was followed into a
  folder below, and no longer is.
- An image viewer's saved pane whose current image name hides a slash is now refused, so the pane shows the
  placeholder and keeps its bytes. No build writes such a name, so no version moved.
- A path under `/dev` is now judged by its first name, so `//dev/null` is under `/dev` too. The test of the text missed
  it for a reason that was not a mark.
- A trailing slash after a name that ends in U+0600 stayed on a path brought under `/private`. It is trimmed by its
  byte.
- The check catches each form that "Whether a check keeps new sites out" names. A method form is caught with any literal
  that holds a slash. A prefix put in a variable first is caught as a join that ends in a slash, or as a literal with a
  slash at its edge bound to any name. A closure is caught comparing its argument, numbered or named, with `"/"`. It
  scans the Swift of the app, the helpers, and the package's sources, and not the tests or C.
- What a scan of text still cannot see is in its header. A prefix that a function returns or another file declares is
  one, and so is a variable bound to a literal whose only slash is in its middle, which no scan can tell from an
  address or a type name.
- It holds 58 exemptions. Twenty are real paths that are used whole, such as a shell's path or a folder that the helper
  splits. The rest are strings that are not paths.
- `NSString` and `URL` path calls are outside this proposal and the check does not see them. A probe on macOS 27.0 found
  that they keep a mark with its name after a slash.
- A driver's path of `/<mark>x` resolved under the driver's start folder before, and now resolves to `/<mark>x`, which is
  read as correcting a misreading under ADR-13; see the Decision Log entry of 2026-12-30 on that reading.

## Decision Log

- 2026-12-30: Review start: 3 milestones, 0 settled decisions, 5 risks, no `**Live after:**` lines, no row gates, and no
  out-of-scope statements, as of the commit "Open UTERM-092 for path checks that split by characters"; the user asked
  for a review of the open questions.
- 2026-12-30 (autonomous): the helper lives in a new target with no dependencies, `PathNames`, and the code that already
  splits by bytes calls it.
- 2026-12-30 (autonomous): names are compared whole, as each site compares them today, and prefix tests that decide
  access become `PathComparison.isInside`.
- 2026-12-30 (autonomous): the policy file's reader uses the byte rule alone, with no format change and no reader for an
  old form.
- 2026-12-30 (autonomous): the approval sheet does not change.
- 2026-12-30 (autonomous, addition): a check script fails on a new split or test of text at a slash by characters. It
  exempts single expressions, each with a reason.
- 2026-12-30 (autonomous): the risk of an entry that stops being read is accepted at low likelihood and low impact. The
  risk of a worked-around check script is mitigated by a reason on each exemption.
- 2026-12-30 (autonomous): the parent folder of a script's input file is cut by the helper in M1, not M3, since it sets
  which folder the user is asked to grant.
- 2026-12-30 (autonomous): `isPlainAbsolute` and `HostLaunchScope.allows` move from M2 to M1, since they are the rule
  that `plainComponents` states.
- 2026-12-30: Review gate: kept all. The user chose the check script (addition).
- 2026-12-30: accepted by the user.
- 2026-12-30: Scheduled as UTERM-092 M1-M3 in queue.md.
- 2026-12-30 (design-critic): the walk that records links, the policy file's reader, and `LinkedFolders` change in M1,
  not M2, since `LinkWalk` changes with the splitter.
- 2026-12-30 (design-critic): an entry the policy file's reader cannot read is kept unread and grants nothing. It does
  not make the file unreadable, so no candidate rests on that.
- 2026-12-30 (design-critic): `SourceAccess` cannot hold the one helper, since `FileWatching` and `ScriptWire` cannot
  call it.
- 2026-12-30 (design-critic): not checked by the critique: the VM runs in the bug file, the count of about 25 files,
  and whether a read or launch can follow from `/approved/../<mark>x`. It read the code and ran two probes of string
  behavior, and ran no package test.
- 2026-12-30: ADR candidate (cuts across the system): a check on a path judges the same names the kernel will act on.
  Undecided. Found in UTERM-092 M1.
- 2026-12-30 (run best guess): M2 is built. Its third check said "`MachOLoadCheck` refuses a system load path with a
  `..` before a marked name, and one that climbs out of the package that way". `MachOLoadCheck` reads every load path
  by its bytes, so the check now says so, and says that a marked name inside the package or a system folder is accepted
  where it was refused. Converting only the refusals would have left the check cutting a prefix by characters, which
  drops a mark with its slash.
- 2026-12-30 (run best guess): M3 is built. Its second check said "and the three test hooks in `App`". A fourth test
  hook tests a process's path at its end, and the check script flags it, so the check now says "the test hooks in
  `App`".
- 2026-12-30 (run best guess): M3's last check said "each exemption says why its string is not a path". The check now
  flags a path written into a variable or a list, as a prefix put in a variable first would be. A path used whole takes
  an exemption, so the check now says "why its expression reads no path by characters". The mitigation of "A site is
  missed" said "why the string is not a path", and changed with it.
- 2026-12-30 (run best guess): a driver's path of `/<mark>x` was read as relative and resolved under the driver's start
  folder. It now resolves to `/<mark>x`. This corrects a misreading and does not reinterpret an older program's message
  under ADR-13 C1: `docs/scripting.md` gives the start-folder rule only to a relative directory, and a string whose first
  byte is a slash was never relative. ADR-13 has no carve-out for a bug fix, so this rests on reading "old meaning" as
  the wire's documented meaning. Both wires are at version 0.

## References

- [The bug file](../bugs/20261224-a-name-that-starts-with-a-combining-mark-hides-a-slash-from-path-checks.md), with the
  probes of 2026-12-28 and the critique of the same day
- `docs/saved-state.md`: what a build keeps when it cannot read saved data
- "Accept a path whose first name starts with a combining mark" and "Move through folders and open files in the File
  Explorer": the commits that fixed `AppletDirectory`, `DirectoryResolver`, and the File Explorer
