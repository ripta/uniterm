# A respelled `@rpath` load lets a packaged library's own loads go unchecked

**Status:** open
**Purpose:** every library a native controller loads is a system library or a packaged file, and so is each one that a
packaged library names, per "Verified artifact and run binding" in
`spec/proposals/UTERM-004-control-and-trust.md`, lines 586 to 593, and the doc comment on `MachOLoadCheck`.
**Reach:** the author of a native controller package, across the boundary of the package's approval. The author writes
the entry's load commands. A library outside the package then runs in an approved controller, though the approved
version does not cover its bytes, and whoever can write its path can change it later. The same proposal already accepts
that a native entry can `dlopen` anything at run time, so the author gains no new power over the Mac.

## Observed

The load check accepts an entry that has both a system search path and a packaged one, and loads
`@rpath/sub//lib.dylib` while the package lists `lib/sub/lib.dylib`. dyld loads the packaged library. The check never
read it, so what it loads can be anything, such as a library outside the package and the system.

`@rpath/Sub/lib.dylib` does the same on a volume that ignores case, which is the default.

## Cause

In `Packages/UnitermKit/Sources/ControllerPackage/MachOLoadCheck.swift`, lines 82 to 102:

- Each search path is joined to what follows `@rpath/`.
- The system candidate, such as `/usr/lib/swift/sub//lib.dylib`, passes `isSystem`, which allows an empty name. No such
  file exists.
- The packaged candidate is `lib/sub//lib.dylib`. It matches no listed path as a whole string, so it is dropped.
- The load passes, since one candidate is a system path.

Without a system search path the load is refused. The gap is older than the split of paths by bytes, which left the
matching as it was.

## Repro

Run on macOS 27.0, on 2026-12-30, on an APFS volume that ignores case. The binaries were built with `clang`:

- `outside/evil.dylib`, outside the package, prints a line from a constructor.
- `lib/sub/lib.dylib` in the package loads `outside/evil.dylib`.
- `bin/tool` has the search paths `/usr/lib/swift` and `@loader_path/../lib`, and loads `lib.dylib` through `@rpath`.

`MachOLoadCheck.swift` was compiled with `PathNames.swift` and a small caller, and given the two packaged files:

| The entry loads | Expected | The check | Running `bin/tool` |
|---|---|---|---|
| `@rpath/sub/lib.dylib` | refused | refused, for `outside/evil.dylib` | loaded the outside library |
| `@rpath/sub//lib.dylib` | refused | passed | loaded the outside library |
| `@rpath/Sub/lib.dylib` | refused | passed | loaded the outside library |

The linker removes a double slash from an install name, so `install_name_tool -change` set it on the built entry, which
was then signed again.

Traced, not run: a run through `uniterm controller run`, with the app's snapshot of the package. No test was added to
the package.

## Fix

Design call for the empty name, with its options:

- Refuse a load path that holds an empty name. It is the stricter rule, and no linker writes such a path. A binary
  edited to hold one that works today would be refused.
- Drop empty names before matching a candidate against the listed files. The library is then checked like any other.
  The check keeps reading a path as the kernel does.

Neither covers the case of a name. A second design call, for that:

- Match a packaged candidate to the listed files as the volume compares names, and check what it matches.
- Refuse a load whose packaged candidate differs from a listed file only by case.

Either way, the test is an entry with a system search path and a packaged one, over a library that loads from outside.
