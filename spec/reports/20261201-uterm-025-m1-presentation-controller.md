# UTERM-025 M1: present a Markdown deck

Sixth and last row of the `/work-queue next 6` run that began 2026-12-01. The run state and the plan's best guesses
are in [the first row's report](20261201-uterm-032-m1-m2-run-time-input-file.md). Every commit is in this repo, on
`agent/petunia`.

This row's base is "Mark UTERM-030 implemented and move its row to history".

## UTERM-025 M1: present a Markdown deck

Commit: "Add an example presenter that steps a Markdown deck".

`examples/presenter/presenter.janet` is a declared Janet controller. It is not bundled with the app. It takes the deck
as its input file and splits it into slides. It checks every slide before any pane opens. Then it opens a slide pane
right of the starting terminal, at two thirds, with one retry at equal weight. It steps the deck on Next Slide and
Previous Slide, from the palette or the arrow keys, Page Up and Page Down, and Space. Stop Presentation ends it.
`deck.md` and `chart.png` sit beside it as a synthetic sample. No app source code changed.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass.
- `PresenterExampleTests` drives the real example bytes through the Janet shim against a fake host. Its tests cover
  each splitting rule, definitions, size and content checks, layout, and the command loop. It also lints the example.
- The full `caffeinate -dimsu make test-package` passed in 757 s, and in 769 s after the review fixes.
- The full `caffeinate -dimsu make test-app` passed in 1981 s on the tree before the review fixes. The fixes moved two
  shared UI helpers, so the full suite ran again on the final tree: 300 tests, 0 failures, 2009 s.
- After the fixes, `PresentationUITests` passed both its new tests, and `TextViewerUITests` passed all 24 with the
  moved helpers.
- Screenshots viewed:
  - The slide pane opens at two thirds.
  - The keys badge shows while the presenter takes keys.
  - Images load after the terminal is disconnected.
  - A step past the end posts "This is the last slide."

### Best guesses from the implementer

These are in the Decision Log.

1. The proposal's layout sketch used the retired `:pane` key. It now uses `:pane-id`.
2. The literal splitting rule could never split a second `---` right after a separator. The rule now also splits
   after a separator, as CommonMark does.
3. A label with a backslash is always sent, like a non-ASCII label.
4. A slide that holds only definitions is dropped, and its definitions still apply to the other slides. A deck of
   only such slides is refused as empty.
5. DEL is refused with the other control characters.
6. A failed start prints the full problem list to the terminal and posts its first 1500 bytes to the status bar,
   because the helper cuts an error at 1023 bytes.
7. Five failed reads in a row end the run, with 0.5 s between them, so a persistent failure never spins.
8. The usage line names the remote-control step. The command prints its own usage before the script runs when no
   deck is named.

### Review findings

- Fixed: the images amendment lacked its in-place marker.
- Fixed: the usage line did not name the remote-control step.
- Fixed: no test covered Revoke All Controllers with the terminal disconnected and the slide pane closed. A new UI
  test does.
  - SIGTERM is covered only by inference. No test drives an ended read from SIGTERM. As built names the nearest host
    tests.
- Fixed: five failed reads could end a talk within milliseconds. Each failed read now waits 0.5 s, and a test pins it
  through a pause hook.
- Fixed: a slide of only definitions showed as blank.
- Fixed: the UI test sent its first key as soon as the page appeared. It now waits for the slide pane to report
  itself focused.
- Fixed: two UI helpers were copies of TextViewerUITests' helpers. They now live in `UnitermUITestCase`.
- Fixed: two comments.
- `adr-impact` found no conflict.

### Note

An intermediate UI run wrote the real user and host name into screenshots under the session scratchpad (`shots/run4`).
They are outside the repo and were never committed.

## Row review: UTERM-025 M1

The holistic review found no correctness or security defects. It confirmed that the example uses every API exactly as
`docs/scripting.md` documents it, and that the moved UI helpers still prove what they did. `adr-impact` found no
conflict.

Fixed, in "Prove the presenter's SIGTERM check and tidy UTERM-025's text":

- The SIGTERM check was met only by inference. A new `DeclaredFileRunTests` test runs the real command with a waiting
  command read, then sends SIGTERM. It shows that the helper exits and that no command or read is left. The pane
  keeping its last slide is covered by the slide image tests and the presenter UI test.
- The example's header now carries `:id "dev.example.presenter"`, with a comment saying the id is optional and that it
  enables Trust This Identity.
- The 2026-12-01 Decision Log entries moved to the end of the log.
- Live citations of the superseded ADR-09 now cite ADR-14 P12.

Checks: `make fmt-check lint check`, `proposals.py check`, PresenterExampleTests, DeclaredFileRunTests, and
`PresentationUITests` pass.
