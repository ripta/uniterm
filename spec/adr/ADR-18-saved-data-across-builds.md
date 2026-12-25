# ADR-18: Saved Data Across Builds

**Status:** proposed
**Date:** 2026-11-26

## Context

uniterm saves data for itself and reads it back in later launches. Builds of different ages read the same saved data.
A user may run a newer build, then an older one, then the newer one again. Two builds may also run at once. A newer
build saves entries an older build has never seen.

An older build that meets such an entry has three poor choices. It can refuse everything saved beside it, and the user
loses what they had. It can drop the entry, and the newer build loses it. It can guess what the entry means, and act
on a meaning nobody gave it.

## Principles

- **P1**: A build keeps using the saved data it can read, even when some of it cannot be read. Refusing everything
  over one entry punishes the user for having run a newer build, and makes every upgrade one-way.
- **P2**: A build keeps saved data it cannot read, exactly as written, and writes it back unchanged. The newer build
  that saved it then finds it again.
- **P3**: A build does not act on saved data it cannot read. That data grants nothing, runs nothing, and changes no
  behavior. A guess at its meaning could grant a power the user never gave, against ADR-14, or run a program the user
  never asked for, against ADR-03.
- **P4**: What a build keeps unread is a whole entry with a meaning of its own, never an unknown part inside an entry
  it otherwise reads and acts on. An entry read with a part dropped is acted on with a meaning its writer did not give
  it.
- **P5**: Where the user can see, edit, or revoke single entries in a store, the user can see that the store holds data
  this build cannot read. An older build cannot edit or revoke what it cannot read. Without a sign of it, a user could
  believe an approval revoked, or a setting gone, while a newer build still holds it. A store the user can only erase
  whole needs no sign, since the erase covers that data under C2.

## Carve-outs

- **C1** (relaxes P1): when the entries a build can read depend on an entry it cannot read, the store is kept aside
  whole, and the build starts that store fresh. The readable entries have no meaning apart from the unreadable one,
  so there is nothing to keep using. P2 still holds: the store is kept, not discarded.
- **C2** (relaxes P2): when the user asks to erase a whole store, the erase covers the data this build cannot read.
  The user asked for the data to be gone. Data kept through an erase would leave behind what the user meant to remove,
  and the user could not tell. P3 still holds: the build acts on nothing it cannot read, and removes it unread.
- **C3** (relaxes P1 and P2): before uniterm's version 1, a saved format may change in a way that breaks them, and
  saved data may be lost. The formats are still settling, and holding every early shape would cost more than the data
  is worth. From version 1, a change that must break P1 or P2 is an explicit breaking change, with an automated
  migration where one is needed. P3 still holds: a build acts on nothing it cannot read, before version 1 as after.

## Consequences

- A store must let a reader tell where one entry ends and the next begins, so it can skip an entry it cannot read.
- Entries a build cannot read stay until a build that reads them rewrites or removes them. A user who wants one gone
  removes it in a build that understands it, or erases the whole store under C2.
- Adding a new kind of entry no longer needs a new file or a new store version. A change to what an existing kind
  means still does.
- Stores a build keeps for itself are covered. Files a user saves and exchanges, such as exported tab sets, are
  documents with their own formats, and ADR-13 covers external wires.

## Alternatives Considered

- **Fail the whole store on any entry a build cannot read.** It is the simplest reader. It loses every readable entry
  along with the unreadable one, and in a trust store it removes every approval the user gave.
- **One file per kind of entry.** An older build never opens a file of a kind it does not know. Each new kind then
  needs a new file, and a new kind inside an existing file still fails the whole file.
- **Keep unknown parts inside entries the build reads.** Additive changes would need no new kind. But every reader
  must carry unknown parts through, and one careless reader loses data.
- **Bump the store's version on every addition.** An older build then refuses every store a newer build touched, which
  is the loss P1 forbids.

## Amendments

- 2026-12-08: Added C2, which lets a user's erase of a whole store cover data the build cannot read. P2 as written
  left that data on disk after the user asked for the store to be emptied. Nothing was removed.
- 2026-12-08: Narrowed P5 to stores where the user can see, edit, or revoke single entries. Its reason is a user who
  believes one entry revoked or gone. That cannot happen in a store the user never sees and can only erase whole.
  Removed: "The user can see that a store holds data this build cannot read."
- 2026-12-24: Retitled from "Stored Data a Build Cannot Read Is Kept, and Never Acted On", and reworded P1 to P4 to
  say what a build does. No meaning changed. Removed from P4: "A reader can also drop unknown parts silently, as
  Swift's `Codable` drops unknown keys by default, so the loss would go unseen."
- 2026-12-24: Took the names of today's stores and their history out of Context, Consequences, and C1, since the rule
  holds for whatever uniterm saves. Removed from Context: "That is the layout file, the controller trust store, and
  the browser's HSTS store. Planned work adds more, such as remembered approvals for exec drivers in UTERM-066." and
  the paragraph that began "When this ADR was written, an older build failed a whole store over one such entry." and
  "ADR-06 already keeps an applet payload it cannot read as exact bytes, and writes it back unchanged. This ADR states
  that rule for every store a build keeps for itself." Removed from C1: "A pane nested inside a node of a kind the
  build does not know is one example." Removed from Consequences: "The trust store now reads each approval on its
  own, and meets P1 through P5 for them. The layout file meets P1 for applet payloads. Its envelope keeps the whole
  file aside on any newer version, which meets P1 only where C1 applies."
- 2026-12-24: Moved the version 1 limit from Context into C3, so it has a handle. Removed from Context: "The guarantee
  starts at version 1. Before then, uniterm's formats may break as often as needed. From version 1, these principles
  hold. A change that must break one of them is an explicit breaking change, with an automated migration where one is
  needed."

## References

- [UTERM-066](../proposals/UTERM-066-verified-identity-for-exec-drivers.md): originating proposal
- [UTERM-067](../proposals/UTERM-067-stores-keep-what-they-cannot-read.md): applies it to the trust stores
- [ADR-03](ADR-03-restored-state-never-runs-a-program.md): restored state never runs a program unasked
- [ADR-06](ADR-06-layout-file-versioning-and-schema-ownership.md): the layout file
- [ADR-13](ADR-13-outside-wires-stay-compatible-across-versions.md): external wires
- [ADR-14](ADR-14-a-controller-controls-what-it-opened.md): remembered approvals and their scope
