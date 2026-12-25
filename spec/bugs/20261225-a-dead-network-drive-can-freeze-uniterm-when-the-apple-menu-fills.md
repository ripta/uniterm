# A dead network drive can freeze uniterm when the Apple menu fills

**Status:** open
**Validation:** not confirmed for a user's own action. Two UI tests froze this way. In both, XCTest's accessibility
snapshot filled the menu. Nobody has tried a click on the Apple menu, or VoiceOver.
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

The read waited for a lock inside the SMB file system. A lookup helper that had already been killed was still in a call on
the same share, waiting for the server. The landing session that captured the spindumps reports that the helper held the
lock.

It is not known whether the frozen share had to hold a recent item, or whether any mounted share is enough. It is also
not known whether other apps freeze the same way.

## Repro

Not run by hand. In the test VM:

1. Mount a loopback SMB share, and open a file on it, so that it may appear in Recent Items.
2. Start uniterm, then freeze the server with a `pfctl` rule that drops its port.
3. Make a lookup on the share, so that a call is stuck there.
4. Click the Apple menu. Then repeat with VoiceOver reading the menu bar.

Expected: uniterm goes on answering. Seen in the two UI tests: the main thread waits for the server.

Run the same steps on another AppKit app. If it freezes too, the fault is in macOS.

## Fix

Not known. Find out first whether a user's click or VoiceOver reaches this path, and whether another app freezes too. The
calls are Apple's, and uniterm sets only the main menu, in
`Packages/UnitermKit/Sources/WindowKit/Menu/CommandMenu.swift`. If the fault is in macOS, the choice is between a report
to Apple and a way to keep Recent Items out of uniterm's Apple menu. Whether AppKit allows the second was not checked.
