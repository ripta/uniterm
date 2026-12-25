# UTERM-089 M1 to M9: Lookups in a Helper That uniterm Can End

<!-- session-report owner: 95f784b6-86c3-491b-8a63-8616cfccf1f2 -->

Work-queue run with one row. UTERM-089 moves folder and file lookups out of uniterm into a helper process for each
drive, so a drive that stops answering cannot hold back the others. This report carries the run state.

## Status

| Milestone | Run status |
|---|---|
| UTERM-089 M1 | DONE |
| UTERM-089 M2 | QUEUED |
| UTERM-089 M3 | QUEUED |
| UTERM-089 M4 | QUEUED |
| UTERM-089 M5 | QUEUED |
| UTERM-089 M6 | QUEUED |
| UTERM-089 M7 | QUEUED |
| UTERM-089 M8 | QUEUED |
| UTERM-089 M9 | QUEUED |

No row is held or blocked. The run is serial, with no row branch or worktree. The run and the row start from the snip
marker that follows "Schedule UTERM-089". The specs live in this repo, so the code commits are the specs commits.

`make ci-waiting-evidence` ran once at the start. Nothing it watches had fired. The pull request runs toward the next
first-try measurement stood at 22 of 50.

## The user's decision at the start

The local disk is never held back, even if a helper stuck behind a permission prompt cannot be ended. Stuck helpers may
then pile up on the local disk until the prompt is answered.

## Awaiting the user's ruling

1. **The helper ships under the sandbox profile with folder permissions unproven.** The user decided that it ships under
   the profile when M1 shows that folder permissions still work under it. The test VM never asked for a permission, so
   M1 could not show it. The run keeps the profile on, as a pending override. M10 proves it on a real Mac, and the helper
   ships without the profile if permissions fail there.

## Best guesses from the plan

1. The check on a real NAS becomes a milestone of its own, M10, since it needs a person.
2. "In one reply" in M3 means one open folder, sent as several messages.
3. Each drive gets 8 calls at once, with 2 kept for terminal folder checks. A withdrawn lookup counts as stuck after 2
   seconds. Viewers get 4 reads at once for each drive.
4. The notice for a waiting open appears after 0.5 seconds, as a banner in the window that would take the file. With no
   window, one opens to hold it. It never takes the focus.
5. A program's waiting open shows the same notice.
6. A mount point lists as a folder from the mount table, with no package lookup.
7. Test hooks for a stalled drive exist in debug builds only.
8. UTERM-087 and UTERM-050 are amended only where this work makes them untrue. Text that the user decided stays.

## Check scope

The project has no suite map, and its "Test Scope" rule governs. Each milestone runs `make fmt`, `make lint`,
`make check`, the full `make test-package`, and the UI classes its changes reach. Builds and tests run in the
`uniterm-ui` VM.

## M1: the helper and its messages

### What landed

Two commits. "Close every file descriptor a peer passes" fixes older shared code that the review led to. "Add a helper
process for folder and file lookups" holds the milestone. The app bundle has the helper, and nothing starts it yet.

### Checks

All ran on the final files. Builds and tests ran in the `uniterm-ui` VM.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,439 tests, 45 skipped, 0 failures |
| `make test-package`, with the socket fix alone | 8,395 tests, 45 skipped, 0 failures |
| `make test-helper-sandbox` | Pass, with the sandbox check on the built app |
| `make fuzz` | 37 tests, 0 failures |
| `ImageViewerUITests`, `TextViewerUITests`, `BrowserBlockingUITests`, `ScriptRunUITests` | 74 tests, 0 failures. No session opened outside the build |
| `proposals.py check` | The pending override above, and seven on other proposals from before the run |

- **Scope:** wider than the plan. The socket fix reaches every helper and the script host, so three UI classes were
  added. `docs/glossary.md` changed too. The change reaches a security boundary and a wire format, which was taken as
  given in place of a reach check. The full package suite, the fuzzers, and the sandbox tests cover it.
- **Crash reports:** four from the final package run and eleven from the run of the fix alone. Each one opened was a
  test's own injected fault. None was uniterm's.
- **Test cost:** the project has no `test-cost` target.

### Review findings

| Finding | Disposition |
|---|---|
| The profile let the helper write preferences | Fixed. All but three system services are denied too |
| Folder permissions under the profile were not shown, which the user's decision asks for | Pending override, as above |
| A lookup followed links inside one helper, which the user rejected | Fixed. A link is reported with its target |
| Three denials had no test | Fixed. The tests ask the kernel, and attempt nothing |
| Ends of watches had no limit | Confirmed. With 80 blocked ends a lookup timed out. At most 8 end at once |
| As built left out two failures for names that are not UTF-8 | Fixed |
| A file URL changes the bytes of a name (ADR-19) | Confirmed, and fixed. A bookmark that does not lead back to its file is refused |
| Extra descriptors from a peer stayed open in uniterm | Confirmed in shared code, and fixed in its own commit |
| A passed file is not checked to be a regular file | For M6 |
| An oversized saved bookmark would end the helper | For M8 |

### Best guesses

- The real permission prompt moved to M10 with the NAS check. The VM showed no prompt. Its System Integrity Protection is
  off, which is the likely cause and is not confirmed.
- Core Services' daemon stays reachable from the profile. Without it, a bookmark to another volume cannot be followed.
  What else it would do for the helper was not surveyed.
- A mismatched version gets a message that says it was refused.

### Left open

- A file watch closes its file on a serial queue, which might block on a dead mount. For M4 or M8.
- No test reaches the branch for a control message that was cut off.
