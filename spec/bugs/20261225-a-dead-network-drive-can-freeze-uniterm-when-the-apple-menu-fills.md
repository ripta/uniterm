# A dead network drive can freeze uniterm when the Apple menu fills

**Status:** open
**Estimate:** the code is small, but the design is open: whether uniterm should work around a macOS behavior at all,
and if so how. See "Triage 2026-12-29".
**Observed:** 2026-12-25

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
