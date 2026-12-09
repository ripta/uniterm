# ADR-06: The Layout File Is Versioned in Two Layers, Each With One Owner

**Status:** accepted
**Date:** 2026-11-01

## Context

The layout file is stored data that every later build of uniterm reads. It holds structure that uniterm owns: windows,
the pane tree, and node IDs. It also holds each pane's applet description, whose contents only that applet
understands.

Builds of different ages read the same file. A user may run a newer build, then an older one, then the newer one again.
Each applet's description also changes on its own schedule.

## Principles

- **P1**: The file has two layers, and each layer has one owner and its own version. uniterm owns the envelope: the
  top-level schema version, the windows, the pane tree, and the wrapper around each pane's description, which is its
  applet type, its version, and its payload. Each applet type owns its payload and the payload's version. One owner
  per layer keeps each migration local. uniterm never has to understand an applet's payload, and an applet never has
  to understand the tree.
- **P2**: The envelope carries an integer schema version, and a reader upgrades an older envelope one version at a
  time. An envelope upgrade never reads or changes an applet payload.
- **P3**: Any envelope change that an older reader cannot read back and write unchanged bumps the schema version.
  Bumping on any change that cannot round-trip turns a silent loss into a kept description.
- **P4**: A reader that finds a newer schema version keeps the file aside unchanged and starts a default layout.
- **P5**: An applet upgrades its own older payload versions when it reads them.
- **P6**: Any payload change that an older reader cannot read back and write unchanged bumps that applet's version.
  This includes adding a field that an older reader would drop. An older reader that sees a newer version keeps the
  bytes instead of dropping the fields it does not know.
- **P7**: A description whose type is unknown, whose version is newer, or that cannot be read is kept as its exact
  bytes. It is written back unchanged. So version skew is lossless per pane, and a newer applet's state survives a
  round trip through an older build.

## Consequences

- A description that this build cannot read is never cleaned up, migrated, or scrubbed. It stays as written until a
  build that understands it rewrites it.
- An envelope bump costs more than a payload bump. An older build keeps the whole newer file aside, and a later upgrade
  reads the older build's layout, not the kept-aside one.
- An applet must bump its version for an additive change, even one that a newer reader handles without it.
- The pane tree's node IDs and their high-water mark live in the envelope, per ADR-02.

## Alternatives Considered

- **One version for the whole file.** Every applet change bumps it, and an older build then loses every pane, not one.
- **Readers keep unknown payload fields.** Additive changes would need no bump. But every applet must carry unknown
  fields through its decode and write them back. Swift's `Codable` drops unknown keys by default, so a single careless
  applet loses data.
- **uniterm migrates every payload.** That ties the host to every applet's internals.

## Amendments

- 2026-12-08: Decision and Rationale rewritten as principles P1 to P7 with handles. This is clarifying wording and keeps
  every meaning. Nothing was added or removed.
- 2026-12-08: P3 no longer names a new node kind as a change that bumps the version. A reader that keeps a node it
  cannot read as its exact bytes, and writes it back, can read back and write unchanged a file that holds a new node
  kind. P3's rule then does not ask for a bump. Removed: "A new node kind is such a change."

## References

- UTERM-001: "What layout persistence restores, and in what format"
- UTERM-071: the reader that keeps a node it cannot read
- ADR-02
- ADR-03
