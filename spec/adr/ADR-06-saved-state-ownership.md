# ADR-06: Saved State Ownership

**Status:** accepted
**Date:** 2026-11-01

## Context

A saved layout holds two kinds of thing. One is uniterm's own structure, which holds the windows and panes. The other
is each applet's saved state, whose contents only that applet understands. Each changes on its own schedule.

## Principles

- **P1**: Each part of saved state has one owner, and only the owner reads or changes it. uniterm owns the structure
  that holds the panes. Each applet owns its own saved state. uniterm never has to understand an applet's saved state,
  and an applet never has to understand the structure around it. A change to one then stays with its owner.

## Consequences

- An applet upgrades its own older saved state when it reads it. uniterm does not do it for the applet.
- uniterm carries an applet's saved state without looking inside it.
- What a build does with saved state it cannot read is ADR-18's subject, not this one's.

## Alternatives Considered

- **One version for the whole file.** Every applet change bumps it, and an older build then loses every pane, not one.
- **uniterm migrates every payload.** That ties the host to every applet's internals.

## Amendments

- 2026-12-08: Decision and Rationale rewritten as principles P1 to P7 with handles. This is clarifying wording and keeps
  every meaning. Nothing was added or removed.
- 2026-12-08: P3 no longer names a new node kind as a change that bumps the version. A reader that keeps a node it
  cannot read as its exact bytes, and writes it back, can read back and write unchanged a file that holds a new node
  kind. P3's rule then does not ask for a bump. Removed: "A new node kind is such a change."
- 2026-12-24: Cut down to the ownership rule and retitled from "The Layout File Is Versioned in Two Layers, Each With
  One Owner". The version numbers, the upgrade steps, and the file set aside are how the layout file follows the rule,
  and what a build does with saved state it cannot read is now ADR-18's subject. P2 to P7 are struck and their handles
  are retired.
- 2026-12-24: P1 reworded to state the rule without the file's parts. Removed from P1: "The file has two layers, and
  each layer has one owner and its own version. uniterm owns the envelope: the top-level schema version, the windows,
  the pane tree, and the wrapper around each pane's description, which is its applet type, its version, and its payload.
  Each applet type owns its payload and the payload's version. One owner per layer keeps each migration local. uniterm
  never has to understand an applet's payload, and an applet never has to understand the tree."
- 2026-12-24: Struck P2, which is mechanism. Removed: "The envelope carries an integer schema version, and a reader
  upgrades an older envelope one version at a time. An envelope upgrade never reads or changes an applet payload."
- 2026-12-24: Struck P3, which is mechanism. ADR-18 P4 keeps a build from dropping part of what it reads. Removed: "Any
  envelope change that an older reader cannot read back and write unchanged bumps the schema version. Bumping on any
  change that cannot round-trip turns a silent loss into a kept description."
- 2026-12-24: Struck P4. ADR-18 P1 and C1 govern it. Removed: "A reader that finds a newer schema version keeps the file
  aside unchanged and starts a default layout."
- 2026-12-24: Struck P5. It follows from P1 and is now a consequence. Removed: "An applet upgrades its own older payload
  versions when it reads them."
- 2026-12-24: Struck P6, which is mechanism. ADR-18 P4 keeps a build from dropping part of what it reads. Removed: "Any
  payload change that an older reader cannot read back and write unchanged bumps that applet's version. This includes
  adding a field that an older reader would drop. An older reader that sees a newer version keeps the bytes instead of
  dropping the fields it does not know."
- 2026-12-24: Struck P7. ADR-18 P2 states it for all saved data. Removed: "A description whose type is unknown, whose
  version is newer, or that cannot be read is kept as its exact bytes. It is written back unchanged. So version skew is
  lossless per pane, and a newer applet's state survives a round trip through an older build."
- 2026-12-24: Removed the consequences and the alternative that belonged to the struck principles. Removed from
  Consequences: "A description that this build cannot read is never cleaned up, migrated, or scrubbed. It stays as
  written until a build that understands it rewrites it." and "An envelope bump costs more than a payload bump. An older
  build keeps the whole newer file aside, and a later upgrade reads the older build's layout, not the kept-aside one."
  and "An applet must bump its version for an additive change, even one that a newer reader handles without it." and
  "The pane tree's node IDs and their high-water mark live in the envelope, per ADR-02." Removed from Alternatives:
  "**Readers keep unknown payload fields.** Additive changes would need no bump. But every applet must carry unknown
  fields through its decode and write them back. Swift's `Codable` drops unknown keys by default, so a single careless
  applet loses data."

## References

- UTERM-001: "What layout persistence restores, and in what format"
- UTERM-071: the reader that keeps a node it cannot read
- ADR-02
- ADR-03
- [ADR-18](ADR-18-saved-data-across-builds.md): what a build does with saved state it cannot read
