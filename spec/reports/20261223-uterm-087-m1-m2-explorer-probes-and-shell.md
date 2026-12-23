# UTERM-087 M1 and M2: The File Explorer's Probes and Its Empty Applet

<!-- session-report owner: b268048b-4149-41b9-bc6f-bd6efcd1dc84 -->

Work-queue run started 2026-12-23, one row. This report carries the run state. UTERM-087 adds an applet that lists a
folder. M1 checks the facts its design rests on, in throwaway virtual machines. M2 adds the empty applet.

## Status

| Milestone | Run status |
|---|---|
| UTERM-087 M1 | DONE |
| UTERM-087 M2 | QUEUED |

The row has no dependency. No row is held or blocked. The run is serial, with no row branch or worktree. The run and the
row start from the snip marker that follows "Wrap five long lines in the command results report". The specs live in
this repo, so the code commits are the specs commits.

`make ci-waiting-evidence` ran once at the start. Nothing it watches had fired. The pull request runs toward the next
first-try measurement stood at 16 of 50.

## Best guesses from the plan

1. File Explorer goes last in the launcher and gets no Cmd-digit. Nine entries already use Cmd-1 to Cmd-9.
2. A new pane whose source folder is gone starts in the home folder, as a terminal does.
3. A restored pane whose folder is gone keeps that folder and says it cannot be found. Its saved folder is not
   overwritten. The full set of ways out comes in M4.
4. While the folder is being checked, `currentDirectory` gives the requested path, as the terminal does.
5. The pane keeps a link's own path for its title and saved folder. Only the read-scope check uses the real path.
6. M2 keeps every tab of a saved description that holds several, and writes them all back. M5 then needs no version
   change.
7. The type does not claim `public.folder` until M7, since the catalog audit refuses a second alternate.
8. A program's capture of the pane gets `unsupported-content` until M15.
9. A window title that shows a folder outside a program's read scope is a bug every applet shares, if it is one. It is
   filed, not fixed for the explorer alone.
10. README, glossary, and scripting docs wait for M15.

## Check scope

The project has no suite map. M1 changes no code, so it runs `proposals.py check` and `freeze`. M2 runs the full package
suite, and the project's "Test Scope" rule picks its UI classes. This Mac has no Xcode, so builds and tests run in the
`uniterm-ui` VM.

## Awaiting the user's ruling

M1 left three pending overrides in the proposal. Each sits beside a decision the user made, and that decision's text is
unchanged. None holds M2.

1. **The 1984 date.** On macOS 26.6.2 the date greys a folder or an empty file, and not a file that holds data. The
   recommendation is to give a staging file Finder's type `brok` and creator `MACS` as well, as Finder's own file copy
   does. Kept as written, a file being copied looks finished in Finder, and so does a file a crash leaves behind.
2. **FAT32.** The rule refuses a volume that cannot make a name only when it is free, and reads that from the volume's
   capability. On FAT32 the capability is clear and the call worked. The recommendation is to follow the capability, so
   FAT32 is refused, because nothing measured whether the call is atomic there.
3. **The file-events filter.** The decision filters events to the folder's direct children. An SMB share reports another
   Mac's add, remove, or rename only as an event on the folder itself. The recommendation is to keep that event and list
   the folder again. Kept as written, such a change shows only when the pane next gains focus.

## M1: probes

### What landed

One commit, "Record what the file explorer's probes found". It changes only the proposal: M1's As built block, three
pending overrides, corrected facts in two risks, and new checks on M3, M4, and M10. No product code changed.

### How the probes ran

- Two clones of the `uniterm-ui` VM, `uniterm-probe-a` and `uniterm-probe-b`, on macOS 26.6.2. Both are deleted.
  `uniterm-ui` itself was not started or changed.
- APFS, ExFAT, and FAT32 disk images on this Mac, on macOS 27.0, attached hidden from Finder. All are detached and
  deleted.
- The probe source, raw logs, and screenshots are in the session's scratchpad, in no commit. A reboot can clear them.
  The As built block carries the method and each reading.

### Readings

| Probe | Reading |
|---|---|
| Desktop, Documents, Downloads | Each prompts, and the listing call blocks behind the prompt. Don't Allow gives `EPERM`, with no second prompt. `stat` still succeeds. A network volume prompts too |
| File events | Local APFS, ExFAT, and FAT32 report each change with the entry's path. On an SMB share, the serving Mac's changes arrive as a folder event with no name, or not at all |
| Exclusive rename | APFS has it. ExFAT and a Mac's SMB share do not. FAT32 reports none, though the call worked |
| Free space on a share | The client sees the server's figure. `write` accepted 2 GiB onto a full share, and only `fsync` and `close` failed |
| Finder progress | Finder draws a published `Progress` whose kind is file and that carries the entry's URL |
| The 1984 date | It reads back everywhere. Finder matches exactly 08:00:00 UTC. It greys folders and empty files only |

### Limits

- The permission, share, and Finder readings are from macOS 26.6.2 in a VM. They were not repeated on macOS 27.
- The share was one Mac VM serving another over SMB. The clones could not reach each other, so this Mac relayed the
  connection. No NAS, Windows server, NFS, or AFP share was probed.
- Folders that need Full Disk Access were not probed. Nor was whether a grant in System Settings takes effect without a
  relaunch.
- Whether `renamex_np` with `RENAME_EXCL` is atomic on FAT32 was not measured.

### Deviations from the plan

- Clone A booted with System Integrity Protection off, where nothing prompts. The implementer turned it on through
  recovery, inside the clone.
- A permission prompt for the VM's guest agent blocked share access in clone A. The implementer ended the guest's
  `UserNotificationCenter` to dismiss it, and did not approve it.
- A request from the landing session for one VM slot came mid-run. The probes that needed both clones ran first, and
  clone B was deleted before the rest.

### Checks

| Check | Result |
|---|---|
| `proposals.py check` | Three new findings, one for each pending override on UTERM-087. They clear when the user answers. The five older findings are unchanged |
| `proposals.py freeze` | No hunk on UTERM-087 |

Scope: the plan's. No test suite ran, because no code changed. Nothing widened.

### Review findings

| Finding | Disposition |
|---|---|
| The wording of three of the user's decisions was edited | Fixed. The texts match the base again, and the readings sit in As built |
| FAT32's reading settles a conflict inside the user's rule | Left for the user, as a pending override |
| A share's folder-level event contradicts the filter the user chose | Left for the user, as a pending override |
| The permission risk named M3, which had no check for a refusal | Fixed. M3 and M4 each gained a check |
| The refused-folder advice pointed every refusal at one settings pane | Fixed. It covers the four probed cases only |
| One sentence on listings did not match its log | Fixed |
| M10 had no check for a failure at `fsync` or `close` | Fixed, with a new check |
| M10 ran one order of restoring dates | Fixed, with a new check |

The ADR check found no conflict, no new deviation, and no decision that earns an ADR. It noted for M3 that a listing
blocked behind a permission prompt can outlive its pane. The listed ADR-05 P4 deviation is worded for a copy or move, so
M3 should confirm that reading or widen the wording.

### Best guesses

- The new checks on M3, M4, and M10 are the run's, marked so in the Decision Log.
- A refused folder's message names Privacy & Security, Files and Folders. M1 did not open that pane.

### Edits the run found and did not make

`proposals.py freeze` reports hunks of origin `other` on UTERM-003, 017, 042, 058, 071, 072, and 075. Other sessions
made them. The run left them alone.

### Bugs found

None.
