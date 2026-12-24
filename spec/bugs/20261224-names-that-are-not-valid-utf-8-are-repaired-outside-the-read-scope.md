# Names that are not valid UTF-8 are repaired outside the read scope

**Status:** fixed
**Observed:** 2026-12-24

## Observed

Not confirmed. Found by reading the code. Some code turns the bytes of a name or path into text with replacement
characters when they are not valid UTF-8. The text can then name another file. The read scope's own code now refuses
such a name. These places still repair it, all under `Packages/UnitermKit/Sources/`:

- `ImageViewerModel/OpenedSource.swift`, near line 119: the names in a folder. Opening one can open another image in the
  same folder.
- `ControllerPackage/ControllerDescriptor.swift:765`: the folder of a host that a package launches.
- `ScriptHost/DriverPackageVerifier.swift:68` and `ScriptHost/ScriptControllers.swift:728`.
- `ScriptRuntime/DeclaredFileCommands.swift:208`, `ScriptRuntime/ControllerCommands.swift:380`, and
  `ScriptRuntime/ScriptCommandLocation.swift:32`.

## Repro

Not run, since APFS refuses such names. It needs a volume that allows them, such as some network mounts. Make a folder
whose name holds an invalid byte, and a second one whose name has U+FFFD in that place. Expected: a path into the first
never leads to the second.

## Fix

Refuse the name or path, as `SourceAccess/DescriptorPath.swift` does. The image viewer skips such an entry. A test can
inject the bytes, since the local disk cannot hold them. Trace the package and controller places first, since they judge
what may run.

## Fixed

Each place listed above now refuses a name or path that is not valid UTF-8. So do the places a search found afterward:

- The `uniterm` command's arguments, its `UNITERM_SOCKET`, and the environment it hands a native entry and itself.
- A package's check, which now fails for an unlisted file with such a name.
- A folder or a link that a terminal program reports. A `file:` link whose path escapes decode to such bytes was
  already refused, as a relative path, and now gives the real reason. One whose host escapes decode to such bytes opened
  the local file, and is now refused.
- The command's own path when it is run by one that is not UTF-8, and a package's start folder, which both now give the
  real reason.
- A row of the file explorer with such a name, which no longer takes the kind of the file its repair names.
- An executable's path as the kernel gives it, and `PATH`, `SHELL`, and the debug variables that uniterm inherits.
- An image that a Markdown document names by such bytes.

The image viewer leaves such an image out of a folder, and now says how many it left out. A folder given to a script as
its input now says the same on the run's standard error.

The tests inject the bytes, or hand them to the command as its arguments. They failed before their fixes, with these
exceptions. The tests that hold the native entry's environment and an executable's path to their strict readers were
written after those fixes, and each failed with the old code put back. The image viewer's test of a folder where every
image has such a name was corrected after its fix, and was not run on the old code in that form.

What stays open is in
[paths repaired before uniterm sees them](20261224-paths-repaired-before-uniterm-sees-them-can-open-another-file.md):

- libghostty draws output bytes that are not text as U+FFFD. A click on a path on screen then opens the file that
  really has that name, and uniterm cannot tell the two apart.
- A URL that AppKit or Foundation builds from a path is repaired before uniterm sees it, as from the open panel or a
  drop from Finder.
