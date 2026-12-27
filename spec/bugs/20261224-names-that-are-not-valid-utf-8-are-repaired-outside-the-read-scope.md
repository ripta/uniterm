# Names that are not valid UTF-8 are repaired outside the read scope

**Status:** open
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
