# UTERM-072: The HSTS Store Keeps the Entries It Cannot Read

**Status:** accepted
**Created:** 2026-11-27
**Updated:** 2026-12-09

## Dependencies

- ADR-18, whose principles P1, P2, P4, and P5 this proposal applies to the browser's HSTS file
- UTERM-067, whose M1 found the gaps below
- UTERM-005, which built the browser's HSTS list

## Impacts

- UTERM-073 — "Whether the window shows a count": ADR-18 P5 is narrowed to stores where the user can see, edit, or
  revoke single entries. Open With clears one type at a time, so P5 still covers it. Its risk "ADR-18 is still
  proposed, and P5 may narrow" names a different narrowing.
- UTERM-071 — "Whether Clear Website Data removes kept entries" and "Whether the window shows a count": ADR-18 gained
  C2 and a narrowed P5. The layout file has no whole-store erase, and its notices stay under P5.

## ADR Deviations

- ADR-18 P2 under C2: Clear Website Data erases the whole HSTS store, kept entries included.

## Summary

The HSTS file `Browser/hsts.json` keeps every host entry a build can read, and keeps the entries it cannot, written back
unchanged. Today one bad entry empties the list, and the next change overwrites the file.

## Motivation

UTERM-067 M1 checked the HSTS store against ADR-18.

- P1: `HSTSStore.load` decodes the whole list with `Codable`. One entry that fails to decode, such as a date that is not
  ISO 8601 or a missing field, throws. The store then starts an empty list. The file's version is read first. A version
  other than 1 leaves the whole list unused, though host entries rarely change meaning.
- P2: after an undecodable load, the next `record` or `removeAll` calls `persist`. It writes the new list over the file,
  and every entry that file held is gone. A file at another version is the exception, and stays untouched.
- P3: an unread entry is never used. A lost entry grants nothing either. The list only hides the error page's offer to
  load over plain HTTP, so a lost entry lets that offer show for a host under HSTS. UTERM-005 records that WebKit
  enforces HSTS in its own network process and upgrades the load the offer starts. No test proves that yet.
- P4: `Codable` drops a key it does not know, in an entry and at the top. The next save drops it silently, and the
  version stays 1.
- P5: nothing shows that the file held an entry this build could not read. A clear through Clear Website Data returns
  false for a newer file, and gives no sign for a damaged one. ADR-18 P5 was narrowed on 2026-12-08, and no longer asks
  a sign of a store the user can only erase whole.

The store's own doc comment says a lost entry is "a missing hint rather than lost user data". ADR-18 P2 holds for every
store a build keeps for itself, and the guarantee starts at version 1.

## Design Decisions (Settled)

### What an entry this build cannot read does

Original question: what does the reader do with an entry in `hsts.json` that this build cannot read?

Decision: the reader reads each entry alone. Every entry it reads in full stays in use. Every entry it cannot read is
kept as its exact bytes and written back unchanged on every save. An entry with a key this build does not know is one
it cannot read. A member this build does not know, at the top of the file or inside `list`, is written back as read. A
file that is not JSON is kept aside with a notice, and a fresh list starts.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: ADR-18 P1, P2, and P4, which the user chose for every store in UTERM-067's "Every store is checked". The
entries do not depend on each other, so C1 covers no whole-file rule.

Turned down:

- Moving the file aside whole. Under P4 one new field makes every entry unread, so an older build would move the file
  aside at every launch, and no build reads an aside copy back. Aside copies of visited host names would also outlive
  Clear Website Data.
- Reading each entry alone and dropping the unread ones. It deletes a newer build's entries at the next save, against
  P2.
- Keeping today's reader and recording the list as a hint. It departs from P1, P2, P4, and P5. A lost entry is not
  renewed when it matters, since the list is consulted only after a load got no response, and so no header.
- Keeping the list in memory only. ADR-18 would not apply, and the offer would hide only for hosts seen this session.
- Hiding the offer for a kept entry's host. It acts on an entry this build cannot read, against P3.

### The reader shares the trust store's scanner

Original question: the reader must find where one entry ends. The repo holds three JSON scanners, each inside another
target, and `BrowserModel` depends on none. Which one does the HSTS reader use?

Decision: `PolicyFileScanner` moves out of `ControllerTrust` into a target of its own, and both stores use it. A fault
inside one entry then costs only that entry, as in the trust store.

**Decided by:** user, 2026-12-08

Rationale: it avoids a fourth JSON tokenizer, and it is the one scanner that tolerates a fault inside an entry. It
adds a package target and gives `BrowserModel` its first dependency.

Leaves undone, if left out: the HSTS reader checks the whole file with the system parser first, so one bad string
inside an entry sets the whole file aside. Or it carries its own tokenizer.

### A save reads the file again first

Original question: `HSTSStore` reads the file once at launch, and each save writes its list over the file. Two builds
may run at once. An entry a newer instance writes after this build loaded is gone at this build's next save. Does a
save keep it?

Decision: a save reads the file again first, under a lock. The save runs off the main thread, so the main thread
never waits on the lock or the disk. It applies only the changes this build made since its last read to what the file
holds then, and writes back every kept entry. A clear in one instance then survives a save from another. A clear
awaits its own write before it reports success. Amended 2026-12-08; see Decision Log.

**Decided by:** user, 2026-12-08

Rationale: ADR-18's Context names two builds running at once, and P2's "written back unchanged" fails without this.
Today's store has the same gap for entries it reads, so this fix reaches past the proposal's stated problem.

Leaves undone, if left out: a newer instance's entries written while an older one runs are lost at the older one's
next save.

### Kept entries and the cap

Original question: the list keeps at most 2,048 hosts and prunes the soonest to expire. A build cannot read a kept
entry's expiry, so it cannot prune it by date.

Decision: kept entries do not count toward the cap, and this build never prunes them. Each build prunes the entries it
reads by its own cap.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: counting them would evict readable entries. A file with 2,048 kept entries would leave this build no room
to record a host. Dropping them deletes data this build cannot read, against ADR-18 P2. The file stays bounded by the
caps of the formats in use.

Turned down: counting kept entries, dropping kept entries past the cap, and a byte bound, which guards no failure the
count leaves open.

Leaves undone: a kept entry outlives its expiry until a build that reads it saves. A damaged entry is never pruned.

### What a newer version does

Original question: today a file at a version other than 1 is left untouched, and the build keeps an empty list in
memory. What does a newer version do once each entry is read alone?

Decision: today's rule stays. A file at a newer version is left untouched, and the list stays in memory. The version
never moves for an addition, since an entry with an unknown key is already kept unread. It moves when the file's
envelope changes, or when an existing field changes meaning, as ADR-18's Consequences say. Each save checks the version
again after it reads the file, and writes nothing over a file at a newer version. What a build with this reader does
with an older file is part of "How builds without this reader share the file".

**Decided by:** user, 2026-12-08

Rationale: reading a newer file as an older one would act on a changed field with its old meaning, against ADR-18 P3
and P4. Today's store checks the version only at launch, so a save could write a version 1 envelope over a file a
newer instance wrote meanwhile.

Turned down: writing a changed field under a new key with no version move, the critic's top option. Only the changed
entries would become unread. It departs from ADR-18's Consequences and from UTERM-067's "Version skew".

### Whether Clear Website Data removes kept entries

Original question: a kept entry sits under the name of a host the user visited. Does Clear Website Data remove it?

Decision: a clear removes every entry, kept ones included, and any copy of the file kept aside. A file at a newer
version is removed too. No host name is left on disk. ADR-18 gains carve-out C2 for it. Amended 2026-12-08; see
Decision Log.

**Decided by:** user, 2026-12-08

Rationale: host names the user visited would otherwise stay on disk after a privacy action. When a newer build adds
one field, an older build's clear would remove nothing. A damaged entry's host would stay for good, since no build
reads it. Every build shares one WebKit store, so the same click already deletes a newer build's cookies and logins. A
newer build gets each entry back at the host's next header.

Turned down: removing only the entries this build reads, which is ADR-18 without the carve-out.

### Two entries for one host

Original question: the file's `entries` is a JSON object keyed by host. Suppose this build keeps an entry for a host
unread, and then sees a header from that host. The file would hold two members under one key. A newer build that adds
one field to every entry makes every entry unread in an older build, so this is the common case once entries are kept.

Decision: both are kept. The file holds a list of entries, each naming its host, so two entries may share a host. The
format change moves the version to 2. A header this build reads replaces every entry for that host that this build
reads, and kept entries stay. A host is covered when any entry this build reads covers it.

**Decided by:** user, 2026-12-08

Rationale: it keeps ADR-18 P2 for the kept entry and lets this build record the host. A build from before this
proposal that launches on a version 2 file leaves it untouched. One already running when the file is converted keeps
writing version 1 over it, as "How builds without this reader share the file" states. A list also matches what the
shared scanner reads in the trust store. Amended 2026-12-08; see Decision Log.

Turned down:

- Two members under one host key, the critic's top option. It needs no format change, and a build from before this
  proposal keeps a working list. That older build would drop unknown keys from kept entries and overwrite the file on
  a type change. Repeated keys are also a fault in the trust store's reader.
- A header replacing the kept entry, which loses the newer build's fields against P2.
- The kept entry winning, which freezes this build's list for every host a newer build has seen.

Leaves undone: a `max-age=0` header removes only the entries this build reads. A newer build keeps hiding the offer
for that host until it sees the header itself.

### Whether the window shows a count

Original question: ADR-18 P5 asks that the user can see a store holds data this build cannot read. Does Settings show
it for the HSTS list?

Decision: Settings shows nothing. ADR-18 P5 is narrowed in place to stores where the user can see, edit, or revoke
single entries.

**Decided by:** user, 2026-12-08

Rationale: P5's stated harm is a user who believes something revoked while a newer build still holds it. That cannot
happen here. No screen shows the list's hosts, none removes one host, and the one action on the list is Clear Website
Data, which removes kept entries too. A line would describe a list the window never shows. A count would also miss a
file at a newer version and a copy kept aside.

Turned down: one line beside Clear Website Data, and a count in the clear's result only, which shows nothing while the
data is held.

Leaves undone: the user cannot learn before a clear that host entries this build cannot read sit on disk. The entries
it reads are just as invisible today.

### How builds without this reader share the file

Original question: every build on the machine shares `hsts.json`. What does a build from before this proposal do with
a version 2 file, and what does a build with this reader do with a version 1 file?

Decision: the behavior is stated for each direction, and the loss in a build from before this proposal is accepted.

- A build with this reader that finds a version 1 file reads it entry by entry, and writes version 2 at its next save.
  When any version 1 entry could not be read, the whole version 1 file is copied aside first, and version 2 is written
  after. A quit in between leaves the version 1 file in place. The version 1 reader stays for good and also runs at a
  save's re-read, since an older build can write version 1 again. Amended 2026-12-08; see Decision Log.
- A file at version 0, or with no version, is kept aside like a file that is not JSON, and a fresh list starts. No
  build wrote either.
- The notice for a file kept aside is a log line. No screen shows it.
- A clear leaves an empty version 2 file, so an older build does not start a version 1 file after it.
- A build from before this proposal that launches on a version 2 file leaves it untouched and keeps its list in
  memory. Its clear says the list of HTTPS-only hosts could not be emptied, which is true.
- A build from before this proposal that is already running when the file is converted checked the version only at
  launch. Each host it records writes version 1 over the version 2 file, until it quits. Kept entries, and hosts the
  newer build saved since its last read, are lost each time. The newer build converts the file again at its next save.
- A build from before this proposal fails its whole decode on a version 2 file that holds a kept entry with a short
  `\u` escape. It starts empty, overwrites the file at its next recorded host, and its clear reports success without
  touching the file.
- Two builds with this reader keep each other's entries, through the lock and the re-read. A build that finds a
  version above its own leaves the file untouched.

**Decided by:** user, 2026-12-08

Rationale: every version 1 writer wrote the same two fields, so a version 1 entry this build cannot read comes only
from damage. Keeping the file aside keeps that damage out of the shared file and leaves a copy for recovery by hand.
uniterm is pre-v1 and publishes no builds, so the losses in an older build are accepted, as in UTERM-067.

Turned down: dropping version 1 entries this build cannot read, setting every version 1 file aside, leaving a version
1 file untouched, wrapping an unread version 1 entry in a list entry, and writing version 2 under a new file name,
where an older build's clear would report success with hosts still on disk.

## Design Decisions (Open)

None.

## Risks

- **A host's offer shows again after a bad read** — likelihood: low, impact: medium. A host under HSTS gets the offer
  to load over plain HTTP until its next header. UTERM-005 records that WebKit upgrades the load the offer starts. The
  impact stays medium until a test proves it. Mitigation: the entries a build can read stay in use.
- **Keeping bytes grows the file** — likelihood: low, impact: low. Kept entries sit outside the cap of 2,048 hosts.
  Accepted: each build prunes the entries it reads, so the file is bounded by the caps of the formats in use. A damaged
  entry is never pruned, and comes only from damage.
- **A clear in an older build deletes a newer build's entries** — likelihood: medium, impact: low. Accepted by the
  user: the user asked for the clear, the same click already clears that build's site data, and each entry returns at
  the host's next header.
- **A build from before this proposal keeps its list in memory only** — likelihood: medium, impact: low. It reads a
  version 2 file as newer and leaves it untouched. Accepted: uniterm is pre-v1, and the list only hides an offer.
- **A build from before this proposal overwrites a version 2 file** — likelihood: low, impact: medium. One already
  running when the file is converted writes version 1 over it, and one that meets a short `\u` escape in a kept entry
  starts empty and overwrites. Kept entries and a newer build's hosts are lost, and that build's clear can report
  success with hosts on disk. A running older build also undoes a newer build's clear: its next recorded host writes
  its whole list back. Accepted by the user: it needs an older build run beside or after a new one, uniterm is
  pre-v1, and every lost host returns at its next header.
- **ADR-18 is still proposed** — likelihood: low, impact: low. The clear rests on C2 and the Settings decision on the
  narrowed P5, both added on 2026-12-08. Accepted: the user chose both changes in this review, and a change to either
  reopens its decision here.
- **A quit soon after a header loses that host's save** — likelihood: low, impact: low. A save runs off the main
  thread, so the write may not be done at quit. Accepted: the host's next header records it again.

## Milestones

### M1: The HSTS file keeps what it cannot read

**Status:** NOT STARTED

- A test records an HSTS header for a host in a real web view, follows the plain HTTP offer, and the As built block
  records whether WebKit upgraded the load. This runs first, since the first risk's rating rests on it. It needs a
  trusted certificate on a host name, which the test server lacks today. When WebKit cannot be made to take the
  header, the As built block says why, and the risk stays medium
- One entry this build cannot read leaves every other host in the list in use
- An entry this build cannot read is written back byte for byte on the next change
- A file that is not JSON is kept aside with a notice, and a fresh list starts
- Clear Website Data leaves no host on disk: no entry this build reads, no kept entry, no kept-aside copy, and no file
  at a newer version. Amended 2026-12-08; see Decision Log.
- Settings shows no line for entries this build cannot read. Amended 2026-12-08; see Decision Log.
- A version 1 file is read entry by entry, at launch and at a save's re-read, and a fault inside one version 1 entry
  costs only that entry
- A version 1 file with an entry this build cannot read is copied aside before version 2 is written, so a quit in
  between loses no host and no damaged entry
- A clear leaves an empty version 2 file, and drops any member this build does not know, since it may hold hosts
- A clear reports success only after its write is done, and otherwise says the list could not be emptied
- A header for a host with a kept entry writes a second entry. The kept entry survives byte for byte, and the host is
  covered
- A file is moved aside only under the lock, after it is read again
- A read of the file is bounded in size, and the As built block names the bound
- The version 2 file is `{"version":2,"list":{"entries":[…]}}`, and the version 1 reader finds the members of the
  nested `entries` object
- The lock helper is shared with the trust store, not copied
- Saves and clears from one instance land one at a time, in the order they were issued, so a save issued before a
  clear never lands after it
- A file that must go aside at launch never makes the main thread wait on the lock
- A damaged version 1 file met again does not pile up aside copies or lose an earlier copy's bytes
- A `version` that is negative, fractional, or not a number is kept aside like version 0
- A test pins what a version 1 reader does with a version 2 file that holds a kept entry with a short `\u` escape
- An entry with a key this build does not know is kept unread, not read with the key dropped
- A fault inside one entry's own bytes, such as a bad string escape, costs only that entry
- A member this build does not know, at the top of the file or inside `list`, is written back as read
- An entry another running instance wrote after this build loaded survives this build's next save
- A clear in one instance survives a later save from another instance
- A save that finds the file at a newer version writes nothing
- A save runs off the main thread, so the main thread never waits on the lock or the disk, per ADR-08. Amended
  2026-12-08; see Decision Log.
- A file at version 0, and a file with no version, are each kept aside, and a fresh list starts
- A `max-age=0` header for a host with a kept entry removes only the entries this build reads
- 2,048 kept entries leave this build its full cap of readable hosts
- The trust store's tests still pass with the scanner in its shared target

## Decision Log

- 2026-11-27: Filed as a draft from UTERM-067 M1. The check of every store found the HSTS store short of ADR-18 P1, P2,
  P4, and P5. Nothing is decided.
- 2026-12-08: Review start: 1 milestone, 0 settled decisions, 2 risks, no `**Live after:**` lines or row gates, no
  out-of-scope statements; the user asked for an autonomous review of the whole proposal, at commit "Check every store
  against ADR-18 and draft fixes for the ones that fall short".
- 2026-12-08: Correction of fact. Motivation said "A lost entry also means a host is no longer upgraded to HTTPS, which
  is a missing protection and not a granted power." The first risk said "A host reads as plain HTTP until its next
  header". The browser consults the list only to hide the error page's offer of plain HTTP. Both now say a lost entry
  shows that offer again. UTERM-005 records, as a work-queue best guess, that WebKit enforces HSTS and upgrades the load
  the offer starts. No test proves it, so the risk's impact stays medium. (autonomous)
- 2026-12-08: Opened three questions the code raises: two entries for one host, since the file keys entries by host;
  kept entries and the 2,048 cap, since a kept entry's expiry cannot be read; and how builds without this reader share
  the file. (autonomous)
- 2026-12-08: Settled "What an entry this build cannot read does": each entry is read alone, and an unread one is kept
  as exact bytes. The critic added unknown members written back. Converged in 1 pass. Turned down: moving the file aside whole, dropping unread entries, recording the list as a hint, a list in
  memory only, and hiding the offer for a kept entry's host. (autonomous)
- 2026-12-08: Settled "The reader shares the trust store's scanner": `PolicyFileScanner` moves to a target both stores
  use. The critic raised it. It brings in a package target and `BrowserModel`'s first dependency.
  (autonomous, addition)
- 2026-12-08: Settled "A save reads the file again first": a save re-reads under a lock, so entries another running
  build wrote are kept. The critic raised it. It brings in a lock file and fixes a gap today's store has for readable
  entries too. (autonomous, addition)
- 2026-12-08: Settled "Kept entries and the cap": kept entries do not count and are never pruned here. Converged in 1
  pass. Turned down: counting them, dropping them past the cap, and a byte bound. (autonomous)
- 2026-12-08: Settled "What a newer version does": today's rule stays, the version never moves for an addition, and
  each save checks the version again. The critic's top option moved no version for a change of meaning. The review kept
  ADR-18's own rule for that. (autonomous)
- 2026-12-08: Settled "Whether Clear Website Data removes kept entries" on the answer ADR-18 gives as written: only
  readable entries go. The review and the critic rank removing every entry higher, which needs ADR-18 changed. The
  question goes to the review gate. (autonomous, provisional)
- 2026-12-08: Settled "Two entries for one host": a list of entries at version 2, both kept. The critic's top option was
  two members under one key with no format change. One pass ran, and the dissent goes to the review gate.
  (autonomous, provisional)
- 2026-12-08: Routed ten checks to M1 from the two critiques. Narrowed "A save reads the file again first" to say a save
  applies only its own changes, so another instance's clear survives. It said before: "It writes back every kept entry
  the file holds then, along with this build's changes." (autonomous)
- 2026-12-08: Growth stop. Round 2 added cases that all serve one requirement, ADR-18 applied to this store: the rule
  for two entries under one host, kept entries outside the cap, the version check at every save, and a clear that
  skips kept entries. No further critic pass ran. "Whether the window shows a count" and "How builds without this
  reader share the file" stay open, and the whole-proposal critique did not run. The question of keeping, dropping,
  or narrowing the requirement goes to the review gate.
- 2026-12-08: Growth question answered by the user: the HSTS list keeps following ADR-18, with the cases named then.
  Those are the list format at version 2, kept entries outside the cap, the version check at every save, and a rule
  for what a clear does to kept entries. Turned down: recording the list as a hint, and keeping it in memory only.
- 2026-12-08: Review gate: three decisions asked, one changed. "Whether Clear Website Data removes kept entries" changed
  by the user from "it removes only the entries this build reads, and says that it left the rest" to removing every
  entry, the kept-aside copy, and a newer file. ADR-18 gains carve-out C2 for it. The M1 check said before: "Clear
  Website Data states what it did to kept entries". The user kept the list format at version 2 for "Two entries for one
  host" over two members under one key, and kept the version move for "What a newer version does" over a new field
  name. The risk of a clear leaving hosts on disk is gone. A clear deleting a newer build's entries is accepted by the
  user.
- 2026-12-08: Review gate: the user kept both additions, "The reader shares the trust store's scanner" and "A save
  reads the file again first". (addition)
- 2026-12-08: Settled "Whether the window shows a count", the user's choice: Settings shows nothing, and ADR-18 P5 is
  narrowed in place. The review first leaned to a line beside the button. The critic showed P5's harm cannot happen
  for a list no screen shows and the user can only erase whole. Converged in 1 pass. The M1 check said before: "The
  user can see that the store holds entries this build cannot read, or the As built block records the decision that
  they cannot".
- 2026-12-08: Settled "How builds without this reader share the file", the user's choice: a version 1 file is converted
  entry by entry, and kept aside when it holds damage. The critic added the order of the aside, the lasting version 1
  reader, and the cases where an older build overwrites a version 2 file. Converged in 1 pass.
- 2026-12-08: Correction to the rationale of "Two entries for one host", asked again and kept by the user. It said
  before: "A build from before this proposal sees version 2 and leaves the file untouched, so it never strips or
  overwrites a newer build's entries." An older build already running at the conversion keeps writing version 1. The
  user kept the list format at version 2 with that fact, and accepted the risk.
- 2026-12-08: Whole-proposal critique, sound with caveats, no reversal. Routed seven checks to M1: a clear drops
  unknown members, a clear reports success only after its write, the main path of two entries for one host, a move
  aside under the lock, a bounded read, the version 2 shape, and the shared lock helper. Added Impacts on UTERM-071 and
  UTERM-073, the risk that ADR-18 is still proposed, and the undone clear to the older-build risk.
- 2026-12-08: The user settled four points the critique raised. "A save reads the file again first" now says the save
  runs off the main thread. It said before: "a save reads the file again first, under a lock, as the trust store
  does." The trust store's lock waits with no limit and runs off the main thread, so that wording broke ADR-08 here.
  The M1 check said before: "A save never makes the main thread wait on another instance's lock, and the As built
  block names the bound, per ADR-08". The lock risk became the risk of a quit soon after a header. A damaged version 1
  file is copied aside before version 2 is written. It said before: "the whole version 1 file is kept aside with a
  notice, after version 2 is written." Its M1 check said before: "kept aside only after version 2 is written, so a
  quit in between loses no host". A file at version 0 or with no version is kept aside. Its M1 check said before:
  "each have one pinned behavior, and neither is overwritten unread". The notice for a file kept aside is a log line.
- 2026-12-08: Re-check pass, CONVERGED, with no design-level defect. Routed four checks to M1: save order, a move
  aside at launch, a repeated conversion, and a `version` that is not a whole number above zero. No decision earns an
  ADR: each applies ADR-18, and the two changes to ADR-18 are amendments recorded there.
- 2026-12-08: Accepted, the user's choice. Not scheduled.
- 2026-12-08: Risk review. Restated the file-growth risk, whose bound of 2,048 hosts no longer held. Added the risks of
  a clear that leaves hosts on disk, an older build with a list in memory only, and a save under a lock on the main
  thread. None is rated high likelihood and high impact. (autonomous)
- 2026-12-08: The critique found two bugs in today's store. Both are filed under `spec/bugs` and covered by M1 checks: a
  second running instance's save brings back hosts another instance cleared, and a file with no `version` member is
  overwritten while version 0 is read as newer.
- 2026-12-09: Scheduled as UTERM-072 M1 in queue.md.

## References

- ADR-18: stored data a build cannot read is kept, and never acted on
- UTERM-005: the browser applet
- UTERM-067: stores keep what they cannot read
