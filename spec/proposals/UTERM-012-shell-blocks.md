# UTERM-012: Shell Blocks

**Status:** deferred
**Created:** 2026-10-31
**Updated:** 2026-12-21
**Revisit:** when libghostty can hide rows of its grid, or uniterm draws finished commands itself, and the behavior for
full-screen programs is sketched

## Dependencies

- UTERM-001
- UTERM-085, for where a command starts and ends, its exit code and duration, and copying a command or its output

## Summary

The terminal applet groups each shell command into a block. A block can collapse to show only the command and exit code.
A block's stdout and stderr can be copied separately. UTERM-085 owns where a command starts and ends, its exit code and
duration, and copying a command or its whole output. Amended 2026-12-21; see Decision Log.

## Motivation

Scrollback mixes many commands into one stream. Blocks make each command's output easy to find, fold away, and copy.

## Design Decisions (Settled)

### One command is one block

A block runs from the start of one command to its end.

### Collapse and expand

A collapsed block shows the command and maybe its exit code. An expanded block shows everything, like a normal
terminal.

### Deferred

The write-up has not settled how blocks treat programs that clear the screen or draw full-screen. This proposal waits
for that.

It also waits on libghostty. A collapsed block hides rows, and libghostty's surface owns the grid and draws it. At the
pinned v1.4.0, neither its C API nor its binding actions hide rows. Collapsing needs a patch to Ghostty's renderer and
grid, or a view of finished commands that uniterm draws itself. Added 2026-12-21; see Decision Log.

## Design Decisions (Open)

### Finding block boundaries

Moved to UTERM-085, which settles how uniterm learns where each command is. Ghostty reads OSC 133 prompt marks and keeps
them to itself, so a patch reports them. Amended 2026-12-21; see Decision Log.

### Separating stdout and stderr

A terminal sees one merged stream. Separating them needs shell cooperation, such as redirecting stderr through a second
channel. Decide whether this is worth it.

### Full-screen and screen-clearing programs

How a block treats `vim`, `less`, `top`, or `clear`.

### Customization

The write-up wants block behavior to be customizable later. Decide what is configurable.

## Risks

None identified. The proposal is deferred and commits to nothing yet.

## Milestones

### M1: Collapsible blocks

**Status:** NOT STARTED

- Each command in a shell tab becomes a block
- A block collapses to its command and exit code, and expands again

Amended 2026-12-21; see Decision Log.

## Decision Log

- 2026-10-31: Deferred. The write-up calls blocks pie-in-the-sky until full-screen program behavior is worked out.
  Revisit when UTERM-001 M5 is done and that behavior is sketched.
- 2026-12-21: Narrowed to in-place folding and the split of stdout from stderr. A check against the pinned Ghostty
  v1.4.0 found that folding is blocked: nothing in libghostty hides rows. The user chose to build the rest now as
  UTERM-085, and to keep this proposal deferred.
  - The Summary said: "A block holds the command, its output, and its exit code. A block can collapse to show only the
    command and exit code. The command, stdout, and stderr can be copied separately."
  - "Finding block boundaries" listed two options: shell integration escape sequences, "such as OSC 133 prompt marks.
    Ghostty already supports these", and a uniterm-specific shell hook. Ghostty parses the marks, and reports none of
    them to the host.
  - M1 held a third check: "A block's command and output can each be copied". UTERM-085 M4 builds it.
  - The revisit line said: "when UTERM-001 M5 is DONE and the behavior for full-screen programs is sketched".
    UTERM-001 is implemented. The new line names the Ghostty blocker.

## References

- Original write-up: `~/projects/private_specs/uniterm/spec/research/original-writeup.md`, APPLET-1
