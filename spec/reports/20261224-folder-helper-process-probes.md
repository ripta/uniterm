# Can a helper process free uniterm from stuck folder calls?

**Date:** 2026-12-24

A folder call on a network mount that stopped answering never returns, and uniterm cannot end its own stuck thread.
These probes ask whether a helper process that uniterm can kill would solve that.

**Answer:** on NFS, yes. On SMB, only in part. Killing the helper did not end a stuck SMB call. The app can still leave
that helper behind, start another, and quit cleanly.

## Setup

- The Tart VM `uniterm-ui`, on macOS 26.6.2. Nothing was mounted on the host, whose newer macOS was not tested.
- NFS: the VM's own `nfsd`. SMB: impacket 0.13.1, a small Python server that negotiated SMB 2.002.
- The server was frozen by dropping its loopback packets with `pfctl`. NFS was also tried with `nfsd` stopped, and SMB
  with the server stopped or dead. No real dead drive is needed, so a test can do the same.

## Results

| Question | NFS | SMB |
|---|---|---|
| Do `stat`, `open`, `opendir`, `readdir`, `getattrlist`, and an FSEvents start block? | Yes | Yes |
| Does SIGKILL end the process? | Yes, reaped in 0.1 to 1.2 seconds | No, still there after 15 seconds |
| What remains? | Nothing | A stuck process, in state `U`, until the server answers again |
| Does a forced unmount free it? | Yes | No. The unmount hung too |
| Does the call end by itself? | With the options that NetFS set, after 78 seconds | Not in 150 seconds by default. With `soft`, after 25.5 seconds |

- **The app that started it:** a small C program started a new helper, which answered in about 2 ms, and then exited at
  once. On SMB the old helper stayed, owned by `launchd`.
- **Other work:** with 32 blocked helpers, a local `stat` and a listing of 100 files took as long as with none.
- **Permission prompts:** macOS holds the app responsible, for a child process and for a bundled XPC service. This was
  read from `launchctl procinfo` and the log of `tccd`. No prompt was seen.
- **Cost:** a Swift helper started and answered in 2.9 ms (median). A running helper answered in 0.014 ms, against 0.001
  ms for a `stat` in the caller's own process.

## Size

An estimate from reading the code: about 30 files, in five milestones.

1. The helper, its messages, and the sandbox check
2. A pool that can abandon a helper, with a limit that counts the killed ones not yet gone
3. Listings and folder checks
4. Folder watches
5. Drag checks, and a test on a frozen mount

`HelperWire` and most of `HelperHost` can be reused. `HelperProcess` reports an end only once the process is reaped,
which on SMB may never come, so that part must change. Each mount needs a helper of its own, since killing a shared one
would end the work on healthy mounts. The helper needs file access, so ADR-10 asks it to say why it is not sandboxed and
what bounds it.

## What a helper does not fix

- AppKit's own lookup of dragged files on the main thread.
- The stuck SMB call. Each retry can leave one more stuck process until the server answers, so a limit is still needed.
- File opens, and the folder checks of other applets, unless they move to the helper too. See
  `spec/bugs/20261224-opening-files-on-a-dead-mount-can-park-every-shared-thread.md`.

## Not known

- Which SMB options Finder's Connect to Server uses. `NetFS.h` says soft is the default, but NetFS refused the test
  mount.
- A real SMB 3 server or NAS, AFP, NFSv4, and the host's newer macOS.
- Whether a helper stuck behind a permission prompt can be killed.
