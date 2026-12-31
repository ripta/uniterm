# A dead network drive can freeze uniterm when the Apple menu fills

**Status:** open
**Estimate:** small in code, with one open design decision: work around a macOS behavior in uniterm, and how, or accept
it as a limit. See "Triage 2026-12-29" and "Triage 2026-12-30". A second reading on 2026-12-30 added one: where an
acceptance is recorded. It also found the cause less certain than stated. See "Critique 2026-12-30".
**Observed:** 2026-12-25
**Purpose:** the app keeps answering while outside work is slow or stuck: "The main thread never waits on work whose
duration uniterm does not bound" (`spec/adr/ADR-08-ui-responsiveness.md:14`).
**Reach:** a user with a mounted network drive whose server stopped answering, who rests the pointer on Recent Items in
the Apple menu. The 2026-12-29 probe showed that this step makes the call, and two UI tests showed the call waiting on a
dead share. The two were not seen together, and it is not known whether the share must hold a recent item.

## Observed

uniterm's main thread stopped for at least 60 seconds, so no window answered. macOS was filling the Apple menu's Recent
Items, and it read the attributes of an SMB share whose server had stopped answering. It happened twice in one UI test
run, in the test VM on macOS 26.6.2. A helper probe had mounted the share and frozen its server.

UTERM-089 moves uniterm's own lookups off the main thread. This read is made by macOS inside uniterm, so that work does
not cover it.

## Cause

Both spindumps show the main thread in the same calls. The outermost call is first:

```text
-[NSMenu(Accessibility) _openForInspection:]    AppKit
-[_NSAppleMenu updateMenu:withEvent:withFlags:] AppKit
_prepareRecentItems                             AppKit
LSSharedFileListItemCopyIconRef                 SharedFileList
_LSBindingCreateWithBookmarkData                LaunchServices
CFURLCopyResourcePropertiesForKeys              CoreFoundation
getattrlist                                     libsystem_kernel
smbfs_vnop_getattr, smbnode_lock                smbfs
```

The read waited for a lock inside the SMB file system. A lookup helper that had already been killed was still in a call
on the same share, waiting for the server. The session that captured the spindumps reports that the helper held the
lock.

It is not known whether the frozen share had to hold a recent item, or whether any mounted share is enough. It is also
not known whether other apps freeze the same way.

## Repro

The freeze was not run by hand. "Triage 2026-12-29" ran the path to the read, with no dead share. In the test VM:

1. Mount a loopback SMB share, and open a file on it, so that it may appear in Recent Items.
2. Start uniterm, then freeze the server with a `pfctl` rule that drops its port.
3. Make a lookup on the share, so that a call is stuck there.
4. Click the Apple menu and rest the pointer on Recent Items. Then repeat with VoiceOver reading the menu bar.

Expected: uniterm goes on answering. Seen in the two UI tests: the main thread waits for the server.

Run the same steps on another AppKit app. If it freezes too, the fault is in macOS.

## Fix

Not chosen. The calls are Apple's, in AppKit's private `_NSAppleMenu`. uniterm sets only the main menu, in
`Packages/UnitermKit/Sources/WindowKit/Menu/CommandMenu.swift`. The choices:

- Report it to Apple, and record it as a limit uniterm accepts. The freeze stays.
- Take Recent Items out of uniterm's Apple menu by replacing a method of the private class. This relies on a private
  interface that a macOS update can change, and it takes a standard item away from every user. Not tried.
- Close it as won't fix.

No public AppKit setting for this was looked for in Apple's documentation.

## Triage 2026-12-29

A temporary probe wrapped `-[_NSAppleMenu updateMenu:withEvent:withFlags:]` in uniterm and logged each call, in a UI
test in the VM. No dead share was mounted. The probe was removed.

- Launching uniterm made no call.
- A synthesized click on the Apple menu called it on the main thread. Recent Items got its headings and no entries.
  The probe skipped accessibility inspections in that run, so that the test's own did not fill the menu first.
- Resting the pointer on Recent Items called it again on the main thread. The submenu then held applications,
  documents, and servers, with icons. This is the step a user takes to reach the read.
- An accessibility inspection of the menu made the same calls with nobody opening it. XCTest drove it. VoiceOver was
  not run.

The freeze itself was not reproduced again. It rests on the two spindumps above, which are not in the repo.

Is it a bug? Yes. ADR-08 P1 says the main thread never waits on work whose duration uniterm does not bound, and this
read has no bound. A user with a network drive that stopped answering would lose every window by resting the pointer
on Recent Items. The case against: AppKit makes the call, uniterm adds nothing to it, and UTERM-091 "Reads, saves,
copies, and moves leave uniterm" records that AppKit's calls in the Apple menu stay where they are. That entry says
where that proposal's work goes. It records no deviation from ADR-08, and it does not say a freeze is intended.

Open decision: work around it in uniterm, or accept it as a limit of macOS.

Still unknown: whether the dead share must hold a recent item, and whether other apps freeze too. The menu is AppKit's
own class, so they are expected to.

## Triage 2026-12-30

Traced only. The freeze was not run again. `CommandMenu.swift` still gives the app menu to AppKit as before, at lines
95 and 117, and no code or test under `Packages/`, `App/`, or `UITests/` touches Recent Items in the Apple menu.

What is recorded about these calls:

- `spec/proposals/UTERM-091-read-and-write-files-in-helpers.md:184-188` lists "Calls that AppKit makes in open and save
  panels, in drops, and in the Apple menu" among what stays in uniterm. The section is marked "Decided by: user,
  2026-12-28" (line 197). It settles what that proposal moves into helpers. It does not say whether a freeze from the
  Apple menu is accepted, or rule out a workaround.
- Line 316 of the same file has M6 record the calls of AppKit that can still hold uniterm. M6 is not started.
- Its "ADR Deviations" (lines 22-26) names no deviation from ADR-08. No ADR or other Decision Log entry under
  `spec/adr/` or `spec/proposals/` covers the call.

So the design call is open. The bug file records no chosen fix.

A search of the AppKit headers in the Command Line Tools SDK for "recent items" and "apple menu" found no setting that
removes Recent Items or moves its reads. `NSWorkspace`'s `addsToRecentItems` only controls what gets added.
`NSApplicationPresentationDisableAppleMenu` disables the whole menu. Apple's documentation was not searched.

One more choice, not tried: replace the private method only while a network volume is mounted, so other users keep
Recent Items. It relies on the same private interface and adds a condition to get right.

Recommendation: accept it as a limit of macOS, record that against ADR-08 P1, and report it to Apple. The workaround
depends on a private class that an update can change, and it takes a standard item away.

## Critique 2026-12-30

A second reading upheld the report. The freeze itself was not run, and the spindumps were not there to check.

"uniterm adds nothing to it", under the case against, is not shown. "Observed" says the read waited on a lock in the SMB
file system, and that a lookup helper of uniterm's, already killed, was reported to hold it. Nobody ran the freeze with
no stuck helper. So it is open whether AppKit's read waits on a dead share alone, or only behind uniterm's own helper.
That run could change the options, and it comes before the design call.

UTERM-091 does not make the hold intended. Its line 188, in a section marked as decided by the user, keeps AppKit's
Apple menu calls in uniterm. Line 193 has M6 record which of those calls can still hold uniterm. The sentence under
"Is it a bug?" cites the wrong section: the Apple menu line sits under "Every file call of uniterm's own moves", at
line 163.

A precedent bears on the choice and does not cover this call.
`spec/proposals/UTERM-089-folder-and-file-lookups-run-in-a-helper-uniterm-can-end.md`, lines 410-411, records that the
user accepted AppKit reading dragged files on the main thread for UTERM-087, at low likelihood and high impact.

One more design call, when the freeze is accepted: where that is recorded. "Record that against ADR-08 P1" names no
place. ADR-08's C1, at line 20, covers bounded work only. Either ADR-08 gains a carve-out, or UTERM-091 lists a
deviation. How this bug then closes follows from that.

No test in the repo freezes a share. A cheap test of a workaround would show that Recent Items is gone, and not that
the freeze is.
