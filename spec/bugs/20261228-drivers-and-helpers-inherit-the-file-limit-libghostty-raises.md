# Drivers and helpers inherit the open file limit that libghostty raises

**Status:** open
**Validation:** traced through the code, not run. No harm is known, so whether it is a bug is open

## Observed

libghostty raises uniterm's limit on open files when it starts. By the code, every program uniterm starts inherits the
raised limit, except a terminal's own, which libghostty gives the old limit back. That covers the exec drivers in
`Packages/UnitermKit/Sources/ExecDriver/ExecTransport.swift` and the helpers in
`Packages/UnitermKit/Sources/HelperHost/HelperProcess.swift`.

The doc comment in `Packages/UnitermKit/Sources/LookupServing/LookupFileLimit.swift` says that a helper starts at 256 and
that only the helper's limit is raised. By the same trace, neither is true.

## Is it a bug?

`CLAUDE.md` asks that hidden state flow out of a library be raised with the user as an explicit decision. A driver that
closes or walks every possible descriptor up to its limit is slow with a very high one. Nobody has seen that here.

## Options

1. Give drivers the limit uniterm itself was started with, as terminal programs get, and correct the comment.
2. Keep the raised limit for drivers and helpers, and say so in the comment and in the scripting doc.
