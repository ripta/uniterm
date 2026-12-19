# UTERM-072: The HSTS Store Keeps the Entries It Cannot Read

**Status:** implemented
**Created:** 2026-11-27
**Updated:** 2026-12-11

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
- ADR-18 P1 under C1: the whole file is set aside, and the hosts it could read go unused, when its envelope cannot be
  read. That covers `version`, `list`, or `entries` named twice, and a key that cannot be read at the top or in
  `list`. It covers a `list` that cannot be scanned, a missing or mistyped `list` or `entries`, and a `version` that
  is missing, zero, negative, fractional, or not a number. Which entries the file holds depends on the part this build
  cannot read. Added 2026-12-11; see Decision Log.
- ADR-18 P1, no carve-out: a file at a newer version is left untouched, and the entries in it that this build could
  read go unused, per "What a newer version does". A newer version may have changed what any entry means. Corrected
  2026-12-11; see Decision Log.
- ADR-18 P1, for the proposal's own reason: a file past the 4 MiB read bound that is not at a newer version is set
  aside whole, at version 1 or 2 too, and the hosts it holds go unused. The launch reads at most 4 MiB on the main
  thread, as ADR-08 asks, and a save never writes a file that read would refuse. The save queue judges a file past the
  bound from all of its top-level members, by the envelope rules a file within the bound gets as far as its windowed
  scan checks them, so a newer file is left untouched. A newer file whose only fault lies where that scan does not
  look is left untouched too. Corrected 2026-12-11; see Decision Log.
- ADR-18 P1, for the proposal's own reason: a file whose kept entries fill the 4 MiB bound stops taking new hosts this
  build reads. A save that would pass the bound writes nothing. Its change stays in the list in memory and rides with
  each later save, which fails the same way, so the hosts this build learns are lost when it quits. A clear empties the
  file. The bound keeps the launch read short, and this build cannot prune entries it cannot read. Added 2026-12-11;
  see Decision Log.
- ADR-18 P2, for the proposal's own reason: a version 1 entry this build cannot read is copied aside with the whole
  version 1 file, and is not written back into the version 2 file, per "How builds without this reader share the
  file". Every version 1 writer wrote the same two fields, so such an entry comes only from damage. Added 2026-12-11;
  see Decision Log.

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
file that is not JSON is kept aside with a notice, and a fresh list starts. So is a file whose envelope this build
cannot read, and a file past the read bound that is not at a newer version. The save queue judges a file past the
bound from all of its top-level members. Past the bound, a file that names a newer version stays untouched even when
its only fault lies where that scan does not look. Every build writes `version` as the file's first member, so the
launch can tell a newer file from its start without that read. Amended 2026-12-11; see Decision Log.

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
reads by its own cap. A read of the entries takes at most 4 MiB, and a save that would pass that bound writes nothing.
Amended 2026-12-11; see Decision Log.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: counting them would evict readable entries. A file with 2,048 kept entries would leave this build no room
to record a host. Dropping them deletes data this build cannot read, against ADR-18 P2. The byte bound keeps the read
on the main thread short, as ADR-08 asks, since a file full of entries this build cannot read has no cap this build
knows.

Turned down: counting kept entries, and dropping kept entries past the cap.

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
- A build from before this proposal that launches on a version 2 file holding a kept entry with a short `\u` escape
  reads only the file's version. It sees a newer file and leaves it untouched, as for any version 2 file.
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
  to load over plain HTTP until its next header. A test proved that WebKit upgrades the load the offer starts, in the
  same session as the header. A bad read at launch needs WebKit's own record to outlive a relaunch, and no test could
  show that: a second store over the first one's folders sent the offer over plain HTTP. The impact stays medium.
  Mitigation: the entries a build can read stay in use. Amended 2026-12-11; see Decision Log.
- **Keeping bytes grows the file** — likelihood: low, impact: low. Kept entries sit outside the cap of 2,048 hosts.
  Accepted: each build prunes the entries it reads. A read of the entries takes at most 4 MiB, and a save that would
  pass that bound writes nothing, so a file full of kept entries stops taking new hosts instead of growing. A damaged
  entry is never pruned, and comes only from damage. Amended 2026-12-11; see Decision Log.
- **A clear in an older build deletes a newer build's entries** — likelihood: medium, impact: low. Accepted by the
  user: the user asked for the clear, the same click already clears that build's site data, and each entry returns at
  the host's next header.
- **A build from before this proposal keeps its list in memory only** — likelihood: medium, impact: low. It reads a
  version 2 file as newer and leaves it untouched. Accepted: uniterm is pre-v1, and the list only hides an offer.
- **A build from before this proposal overwrites a version 2 file** — likelihood: low, impact: medium. One already
  running when the file is converted writes version 1 over it. Kept entries and a newer build's hosts are lost. A
  running older build also undoes a newer build's clear: its next recorded host writes
  its whole list back. Accepted by the user: it needs an older build run beside or after a new one, uniterm is
  pre-v1, and every lost host returns at its next header.
- **ADR-18 is still proposed** — likelihood: low, impact: low. The clear rests on C2 and the Settings decision on the
  narrowed P5, both added on 2026-12-08. Accepted: the user chose both changes in this review, and a change to either
  reopens its decision here.
- **A quit soon after a header loses that host's save** — likelihood: low, impact: low. A save runs off the main
  thread, so the write may not be done at quit. Accepted: the host's next header records it again.

## Milestones

### M1: The HSTS file keeps what it cannot read

**Status:** DONE

- A test records an HSTS header for a host in a real web view, loads the address the plain HTTP offer resolves to,
  and the As built block records whether WebKit upgraded the load. This runs first, since the first risk's rating rests
  on it. The test server has no trusted certificate, so WebKit takes the header from its untrusted root only through
  WebKit's own test switch. When WebKit cannot be made to take the header, the As built block says why, and the risk
  stays medium. Amended 2026-12-11; see Decision Log.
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
- The read on the main thread is bounded in size, every read is bounded in memory, and the As built block names both
  bounds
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

**As built:**

- WebKit upgraded the load. A test in a real web view takes the header for `localhost` over HTTPS, the browser's list
  records it from the real response, and a fresh list stands for one that lost the host. The offer's address, resolved
  the way the error page resolves it, landed over HTTPS at the same server. A control test shows WebKit drops the
  header from an untrusted root without the switch, as RFC 6797 asks, so the offer then goes out over plain HTTP. The
  switch is WebKit's private `allowsHSTSWithUntrustedRootCertificate` on an in-memory store, so the test lives in the
  private WebKit module's tests. No keychain or system trust setting is touched.
- The relaunch case is not proven. A probe built a second persistent store over the first one's folders in a
  temporary directory, after the first store was gone. WebKit wrote nothing to its HSTS folder within 15 seconds, and
  the second store sent the offer over plain HTTP. The first risk's impact stays medium.
- Two bounds hold. The launch reads at most 4 MiB, on the main thread. The save queue reads a file past that bound in
  64 KiB windows, and keeps at most 64 bytes of a key and 32 bytes of the `version` value, so its memory stays bounded
  at any file size or count of members.
- A file past the 4 MiB bound is left untouched at launch only when its first member is a newer `version`. The launch
  leaves any other file past the bound in place, starts the list in memory empty, and hands the file to the save
  queue. Under the lock, the queue reads the rest of the same open file the bounded read used, and scans only its
  top-level members. It judges them by the envelope rules a file within the bound gets, as far as the scan checks
  them. A newer version named once in a well-formed object is left untouched, and every save beside it writes nothing.
  Everything else goes aside, versions 1 and 2 included. Saves issued meanwhile run after that decision, in the queue's
  order.
- The scan checks the top-level object's structure, where every string ends, and the count of brackets in nested
  values. It does not look at four things: the grammar inside a nested value; the grammar of a top-level number or
  literal other than `version`, such as `{"a":+++,"version":3}`; the escapes inside a string value; and a key longer
  than 64 bytes, which is never decoded. A file that names a newer version stays untouched even when its only fault
  lies there. Within the bound it would go aside. Untouched is the safe direction, since it never moves a file that
  names a newer version.
- A `version` longer than 32 bytes is judged without keeping it. All digits with a first digit other than 0 read as
  the largest number, as a number past the integer range does within the bound, so the file counts as newer. Anything
  else goes aside. A file cut short while it is scanned is judged as the shorter file. A failed read leaves the file untouched, and the save writes nothing. A file goes aside only
  while the path still holds the file that was judged. Otherwise the queue reads the new file instead.
- Every build writes `version` first, and a test pins that for this build's writer. It lets the launch know a newer
  build's file without the scan. A save whose file would pass the bound writes nothing.
- A change whose save failed at its write is carried with the state of the file as that save read it: the file's
  device, inode, and modification time, and its bytes by length and digest. A save that could not take the lock or
  read the file learned nothing, so it carries its change with the last state this build saw. A later save applies
  what is carried only when the file is still in that state. Otherwise it drops it and applies only its own change.
- The save queue alone decides what is carried, under the lock, after its own read. A change leaves the carried set
  the moment its save lands, so a landed change never comes back.
- A clear whose write failed is owed under the same rule. The next save that finds the file as the clear read it
  writes it from empty, removes the copies the clear could not, and applies only the changes issued after the clear.
  When another writer changed the file first, the owed clear is dropped. A clear that could not read the file owes
  nothing. `removeAll` reports that call's failure either way.
- The carried set holds at most 2,048 hosts. Past the cap, removals go first, so the store fails toward keeping a host
  HTTPS-only. Beside a newer file nothing is carried, since nothing can land there and the list in memory already
  holds every change.
- The reasons for these rules are in the Decision Log entries "M1's guesses", "M1's review fixes", "Row review fixes",
  and "Final review fixes", all of 2026-12-11.
- The scanner and the lock helper moved to a new package target, `KeptFile`. The trust stores and the HSTS store
  import it, and their names stayed.
- Kept-aside copies use the shared kept-copies helper as `hsts.kept-N.json`. A clear removes them, and any staging
  copy a crash left.
- The short `\u` check pins what an older reader does with such a file. A pending override on "How builds without
  this reader share the file" records the result; see the Decision Log entry "Recommended a correction".
- Settings has no line for the list, and none was added, so no test covers it.
- Fixed [20261208-a-second-instance-brings-back-cleared-hsts-hosts](../bugs/20261208-a-second-instance-brings-back-cleared-hsts-hosts.md)
  and [20261208-hsts-file-with-no-version-is-overwritten](../bugs/20261208-hsts-file-with-no-version-is-overwritten.md).
- The WebKit result and the first risk's rating are in the Decision Log entry "M1's WebKit test".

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
  as exact bytes. The critic added unknown members written back. Converged in 1 pass. Turned down: moving the file
  aside whole, dropping unread entries, recording the list as a hint, a list in memory only, and hiding the offer for a
  kept entry's host. (autonomous)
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
- 2026-12-11: M1's WebKit test proved that WebKit upgrades the load the offer starts. It used WebKit's switch to take
  the header from an untrusted root, in one session on an in-memory store. A probe of the relaunch case, two
  persistent stores over one temporary folder, did not upgrade, so the first risk's impact stays medium. Its text now
  states both results. It said before: "UTERM-005 records that WebKit upgrades the load the offer starts. The impact
  stays medium until a test proves it." The first M1 check now says the test loads the address the offer
  resolves to, through WebKit's switch. It said before: "follows the plain HTTP offer" and "It needs a trusted
  certificate on a host name, which the test server lacks today." The tab's own delegate refuses the untrusted
  certificate, so the test drives a web view of its own. (run best guess)
- 2026-12-11: Recommended a correction to "How builds without this reader share the file", found by M1. On macOS 26,
  the deployment target, a build from before this proposal does not fail its decode on a version 2 file that holds a
  kept entry with a short `\u` escape. It decodes only the version, and the system decoder skips the other values
  without checking their escapes. That build reads the file as newer and leaves it untouched. A bad escape, a lone
  surrogate, and a byte that is not UTF-8 behave the same in a probe. A test pins the older reader's real behavior. The
  decision's bullet and the risk "A build from before this proposal overwrites a version 2 file" still say it starts
  empty and overwrites. Both are the user's, so their text stays until the user answers. (run best guess, override
  pending)
- 2026-12-11: M1's guesses. The shared target is `KeptFile`, and the scanner and the lock helper kept their names. A
  read takes at most 4 MiB, and a file past it is kept aside like a damaged one, since this build cannot read it entry
  by entry. A save that would pass the bound writes nothing. A JSON object with the wrong shape is kept aside too: a
  repeated `version` or `list`, or a missing or mistyped `list` or `entries`. Two readable entries for one host both
  stay readable and both cover it, since collapsing them loses one entry's subdomains. A header replaces both. A host
  counts as readable only in normal form, with no control character or replacement character. A member this build
  does not know keeps its key and value bytes, and the writer sets the space around the colon. A version 1 file's
  unknown members carry into version 2. A damaged version 1 file is not copied again when a kept copy already holds
  the same bytes. A file that cannot be moved aside stays, and the save writes nothing. A clear always writes the
  empty file, even when nothing was held. The launch read stays on the main thread, bounded, and the store moves a
  file aside later on its queue. A header is judged against the list in memory, so a `max-age=0` for a host that only
  another instance wrote since the last read is lost. That host's offer stays hidden until its entry expires, which
  errs toward safety. The notice for a file kept aside is an error log line that names the copy and the reason in the
  clear. The rule for a file past the bound here was replaced; see "Row review fixes". (run best guess)
- 2026-12-11: M1's review fixes. A change whose save failed is kept and carried by each later save until one lands,
  at most one per host. A clear drops the ones issued before it, since it erases everything issued before it. A file
  past the read bound has its version read from the start that was read. A newer version leaves it untouched, and a
  version not found there sets it aside, since this build cannot tell it from one it would read. A host normalizes to
  itself: every trailing dot goes, and a host with a control character, a space, or a replacement character is
  refused, so every entry this build writes reads back. A kept-aside notice's reason is fixed text, never the file's
  bytes, since the log outlives Clear Website Data. Added the ADR-18 P1 deviation for the files set aside whole. The
  carry rule and the rule for a file past the bound here were replaced; see "Row review fixes". (run best guess)
- 2026-12-11: Row review fixes. The review found four defects in how a save carried a change whose save failed. A
  carried change overrode another instance's later clear or entry. A change that had landed could enter the carried
  set again, when two saves were queued together and the second failed. A failed clear was undone by the next save,
  which re-read the old file. The carried set, and the per-host record beside it, had no bound. The new rules follow.
  (run best guess)
  - A failed save remembers the file as that attempt read it: its bytes by length and a SHA-256 digest, and its
    identity, the device, inode, and modification time in nanoseconds from the descriptor the read used. A write by
    rename gives a new inode, and APFS does not reuse inode numbers, so another instance's record and clear, which
    leaves the same empty bytes, still counts as a write. The coordinator chose the identity on 2026-12-11, with no
    format change. A missing file counts as a state. A later save applies the carried changes only when its re-read
    finds the same state. Otherwise it drops them and applies only its own change, and the list in memory follows the
    file. This keeps the user's "A save reads the file again first" and "Whether Clear Website Data removes kept
    entries".
  - A save that cannot take the lock, or cannot read the file, learned nothing about it. It keeps the remembered state
    and the carried set, and carries its own change with them. Such a change is dropped when another instance wrote
    before the failed attempt, even if nobody wrote after it. The coordinator accepted that: it errs toward the other
    instance's file, and the host returns at its next header. A file past the bound is a state that never matches.
  - The carried set, the remembered state, and an owed clear live on the save queue. Each save decides what to carry
    under the lock, after its own read. A change leaves the set when its save lands, so it never comes back.
  - A clear whose write failed remembers the state it read and the copies it could not remove. The next save finishes
    it only when its own read finds the same state: it writes the file from empty, with only the changes issued after
    the clear, and removes only the remembered copies. When the state differs, the owed clear is dropped, so a newer
    file, another instance's later entries, and a copy kept aside later all survive. A clear that could not read the
    file owes nothing. What it gives up: a clear that failed and was then overtaken by another writer is never
    finished, and the user was told it failed.
  - The carried set holds at most 2,048 hosts. Expired entries go. Past the cap, removals go first, so the store fails
    toward keeping a host HTTPS-only, then the entries that expire soonest. After a failed write, the list in memory
    holds only what is still carried. Beside a newer file nothing is carried. Nothing can land there, and the list in
    memory already holds every change. This was the simpler of the two options the review named.
  - A file past the bound is left untouched only when its first member is a complete `version` that names a newer
    whole number. Everything else goes aside: bytes that are not an object, a first member other than `version`, a
    value cut off where the read stopped, and 0, negative, fractional, non-numeric, 1, or 2. Every build writes
    `version` first, so a newer build's file is still left untouched. This keeps the user's "How builds without this
    reader share the file" for a file at version 0 or with no version, and the M1 checks on a file that is not JSON.
    It departs from the letter of "What a newer version does" in one case no build writes; see "A newer file past the
    bound". "M1's review fixes" said before: "a version not found there sets it aside, since this build cannot tell it
    from one it would read."
  - One test, "a change whose save failed lands with the next save", now fails its first save at the lock instead of
    putting a folder in the file's place. Its assertions are unchanged. The proofs that a landed change never returns
    and that the carried set is bounded run on the file's own save path, without a store, in milliseconds.
- 2026-12-11: Amended two decisions and a risk the build outgrew. (run best guess)
  - "What an entry this build cannot read does" now names the other files set aside whole. It said before: "A file
    that is not JSON is kept aside with a notice, and a fresh list starts."
  - "Kept entries and the cap" now names the 4 MiB read bound. Its rationale said before: "The file stays bounded by
    the caps of the formats in use." Its turned-down list said before: "and a byte bound, which guards no failure the
    count leaves open." The bound guards the read, as ADR-08 asks, since kept entries have no cap this build knows.
  - The risk "Keeping bytes grows the file" said before: "Accepted: each build prunes the entries it reads, so the
    file is bounded by the caps of the formats in use."
  - `## ADR Deviations` now lists every envelope fault that sets the file aside under C1, the newer version under C1,
    the bound rule above, and the damaged version 1 entry under P2. Its P1 entry said before that a repeated `version`
    or `list`, or a missing or mistyped `list` or `entries`, set the file aside under C1. It said a file past the bound
    was set aside unless its start named a newer version.
- 2026-12-11: A newer file past the bound. "What a newer version does" says a file at a newer version is left
  untouched. A file past the 4 MiB read bound is now left untouched only when its first member is a newer `version`. A
  newer file past the bound with `version` not first would be set aside. No build writes one: every build writes
  `version` first, and a test pins it for this build. A reader that stops at the bound cannot tell such a file from a
  damaged one, and leaving every unclear file untouched stops saves until a clear. The decision is the user's, so its
  text stays, with a pending override. (run best guess, override pending)
- 2026-12-11: Implemented. M1 is built and reviewed. Two pending overrides wait on the user, under "How builds
  without this reader share the file" and "What a newer version does". The browser UI class did not run, and stays a
  check left to the user.
- 2026-12-11: Final review fixes. Correction of fact: the store now honors "What a newer version does" for a file past
  the read bound, and the run withdrew its own pending override. The override let a newer file past the bound go aside
  when its `version` was not its first member. The run built on it, though work builds on the user's decision until the
  user answers. A file past the bound is now judged in two steps. The launch, on the main thread, keeps a file untouched
  when its first member is a newer `version`, and otherwise leaves it undecided. Under the lock, the save queue reads
  the undecided file in fixed windows from the one open file, scans its top-level members, and judges them by the
  envelope rules a file within the bound gets, as far as the scan checks them. A newer version stays untouched, and
  anything else goes aside. Saves issued meanwhile wait behind that decision. So the code no longer departs from the decision, and no override is
  pending on it. This also keeps "How builds without this reader share the file" for a file at version 0 or with no
  version. (run best guess)
  - The line removed under "What a newer version does" said: "**Pending override:** a file past the 4 MiB read bound is
    left untouched only when its first member is a newer `version`. A newer file past the bound whose `version` is not
    first would be set aside. No build writes one, since every build writes `version` first, and a reader that stops at
    the bound cannot otherwise tell a newer file from a damaged one. Recommended by work-queue (run best guess)."
  - The `## ADR Deviations` entry for a file past the bound said: "- ADR-18 P1, for the proposal's own reason: a file
    past the 4 MiB read bound is set aside unless its first member is a complete `version` that names a newer whole
    number. ADR-08 asks for a bounded read, and this build cannot find each entry without reading the whole file.
    Every build writes `version` first, so a newer build's file is left untouched. Added 2026-12-11; see Decision
    Log."
  - "What an entry this build cannot read does" said: "cannot read, and a file past the read bound that does not start
    with a newer `version`. Every build writes `version` as the file's first member, so a reader can tell a newer
    file from its start. Amended 2026-12-11; see Decision Log."
  - "Kept entries and the cap" said: "reads by its own cap. A read takes at most 4 MiB, and a save that would pass
    that bound writes nothing. Amended 2026-12-11; see Decision Log." The queue's scan of a file past the bound reads
    past 4 MiB, so the decision now bounds the read of the entries. The risk "Keeping bytes grows the file" says the
    same now. It said: "Accepted: each build prunes the entries it reads. A read takes at most 4 MiB, and a save that would pass that bound writes
    nothing, so a file full of kept entries stops taking new hosts instead of growing. A damaged entry is never
    pruned, and comes only from damage. Amended 2026-12-11; see Decision Log."
  - The As built bullet on the bound said: "A read takes at most 4 MiB. A file past it is left untouched only when its
    first member is a newer `version`, and a save beside it writes nothing. Everything else past the bound goes aside.
    Every build writes `version` first, and a test pins that for this build's writer. A save whose file would pass the
    bound writes nothing. The one read on the main thread is at launch, under that bound." Its list of reasons said:
    "and "A newer file past the bound", all of 2026-12-11."
  - The rule for a file past the bound in "Row review fixes", and the entry "A newer file past the bound", record the
    first-member rule this entry replaces. The first member now only lets the launch know a newer file without the
    whole read. Those entries stay as written, since the freeze allows no edit to an earlier log entry.
- 2026-12-11: Correction of fact in `## ADR Deviations`. The entry for a newer file named carve-out C1, whose remedy is
  to keep the store aside whole and start it fresh. A newer file is left untouched instead, so C1 does not cover it. It
  is now a deviation with no carve-out, for the proposal's own reason that a newer version may change what any entry
  means. It said: "- ADR-18 P1 under C1: a file at a newer version is left untouched, and the entries in it that this
  build could read go unused, per "What a newer version does". A newer version may have changed what any entry means.
  Added 2026-12-11; see Decision Log." A new entry names the cost of the read bound, which sat only under Risks: a file
  whose kept entries fill the bound stops taking new hosts, and each save's change stays in memory only. (run best
  guess)
- 2026-12-11: Correction of fact on the read bounds. The queue reads a file past the 4 MiB bound in 64 KiB windows from
  the one open file, with small fixed captures, so every read is bounded in memory and only the read on the main
  thread is bounded in size. One pending override remains, on "How builds without this reader share the file". (run
  best guess)
  - The M1 check said: "- A read of the file is bounded in size, and the As built block names the bound". It now names
    both bounds, and As built names the 4 MiB launch read and the 64 KiB window.
  - The rationale of "Kept entries and the cap" said: "to record a host. Dropping them deletes data this build cannot
    read, against ADR-18 P2. The byte bound keeps a read bounded, as ADR-08 asks, since a file full of entries this
    build cannot read has no cap this build knows."
  - The windowed scan does not look at four things: the grammar inside a nested value, the grammar of a top-level
    number or literal other than `version`, the escapes inside a string value, and a key longer than 64 bytes. A file
    past the bound that names a newer version stays untouched even when its only fault lies there. That is the safe
    direction, since it never moves a file that names a newer version. "What an entry this build cannot read does"
    now says so in one sentence after "The save queue judges a file past the bound from all of its top-level
    members." The `## ADR Deviations` entry for a file past the bound said: "The save queue judges a file past the
    bound from all of its top-level members, by the rules a file within the bound gets, so a newer file is left
    untouched." It now says the rules hold as far as the windowed scan checks them, and names the gap.
- 2026-12-11: Pending override answered by the user, on "How builds without this reader share the file": correct the
  text. Correction of fact. The decision's bullet said: "- A build from before this proposal fails its whole decode on a
  version 2 file that holds a kept entry with a short `\u` escape. It starts empty, overwrites the file at its next
  recorded host, and its clear reports success without touching the file." The risk "A build from before this proposal
  overwrites a version 2 file" said: "running when the file is converted writes version 1 over it, and one that meets a
  short `\u` escape in a kept entry starts empty and overwrites. Kept entries and a newer build's hosts are lost, and
  that build's clear can report success with hosts on disk. A running older build also undoes a newer build's clear:
  its next recorded host writes its whole list back." On macOS 26, the deployment target, such a build reads only
  the version, sees a newer file, and leaves it untouched. A test pins that. No pending override remains.
- 2026-12-16: Bug fix, from `spec/bugs/20261211-a-failed-move-aside-past-the-read-bound-loses-a-carried-host.md`. A
  file past the bound now has a state: its identity, the device, inode, and modification time in nanoseconds. It has
  no digest, since the launch reads only its start. "Row review fixes" said: "A file past the bound is a state that
  never matches." That rule dropped a change carried past a failed move aside, though nobody else wrote. The next save
  moved the file aside and wrote a fresh file without the change. It also dropped a failed clear of a file past the
  bound, so a newer build's hosts stayed on disk after the user was told the clear failed. Both now land with the next
  save that finds the same file. A save still drops them when another writer replaced or changed the file.

## References

- ADR-18: stored data a build cannot read is kept, and never acted on
- UTERM-005: the browser applet
- UTERM-067: stores keep what they cannot read
