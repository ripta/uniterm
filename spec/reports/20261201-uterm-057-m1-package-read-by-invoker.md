# UTERM-057 M1: the command reads a controller package

Third row of the `/work-queue next 6` run that began 2026-12-01. The run state and the plan's best guesses are in
[the first row's report](20261201-uterm-032-m1-m2-run-time-input-file.md). Every commit is in this repo, on
`agent/petunia`.

This row's base is "Mark UTERM-034 implemented and move its row to history".

## UTERM-057 M1: the command reads a controller package

Commit: "Stream a controller package's files from the command to the app".

The command reads a package once, through one opened directory descriptor, with the invoker's access. It refuses links,
FIFOs, special files, and unlisted files before it sends anything. Then it streams `controller.json`, the signature, a
table of per-file counts, and each file, over UTERM-034's chunk messages. The app authenticates the peer, then checks
the descriptor, the signature, the table, and the caps before it reads any file byte. It hashes each file against the
digest `controller.json` lists. A Janet package runs from bytes, with nothing under the runs root. A native package's
snapshot is written from the bytes, and the load check, `verifyCopy`, and the lock run on it. Helper tag 10 and app tag
7 are retired by name. The new begin is tag 21, and the new admission is tag 15.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass. `proposals.py freeze` shows no hunk this
  work made.
- `make fuzz` passed in 384 s, with a new fuzz test of mutated count tables.
- The first full `make test-package` ran 4805 tests and had 2 failures, both in `ControllerConsentTests`. Each pinned
  the old behavior: a review path for a package, and a run folder for a Janet run. Both were fixed in the tests, and
  the class passed. After the review fixes, the full `caffeinate -dimsu make test-package` passed in 732 s.
- The full `caffeinate -dimsu make test-app` passed on the tree before the review fixes, in 1864 s. The UI classes the
  fixes reach, `ControllerRunUITests`, `ScriptRunUITests`, and `ControllerConsentUITests`, then passed: 14 tests.
- The UI test bundle builds.

### Best guesses from the implementer

These are in UTERM-057's Decision Log as run best guesses.

1. No second gate. The reader thread checks the descriptor, the signature, and the table itself before it reads the
   first file chunk. The one gate now carries a `StreamGrant`, and one `readChunks` core serves file and package.
2. The begin carries no path, which is the settled decision, so a package review shows no Path line.
3. The table of counts rides the stream after the signature, in path order. A 512-file descriptor plus its table
   cannot fit one frame.
4. The package stall limit is 75 s, above the app's 69 s deadline, which is 5 s plus 0.5 s per MiB for 128 MiB.
5. Content refusals, such as a bad digest, signature, or cap, are not reported as protocol violations. The session's
   `refused` flag then stays unset. Its only reader drops request events, and no request is read before admission.
6. `ControllerSnapshot.create(from:)` is gone. Tests use a fixture helper that goes through the same manifest,
   receiver, and writer. `ControllerTestSupport` now depends on `ScriptWire`.

### Review findings

- Fixed: the listener sent a named refusal for any unrecognized first message before a role was set. Its comment
  claimed only retired tags got one. Now only a retired tag gets the named text, and anything else closes silently as
  before. A test covers both branches.
- Fixed: three UTERM-004 As built markers sat mid-sentence or ran past 120 columns. Each is now on its own line.
- Fixed: the stall limit and the content-refusal choice had no Decision Log entries.
- Fixed: the folder-swap test could not fail, since the begin has no path to swap. It was dropped. The As built block
  and the bug file now name the tests that catch a regression to a path-based read.
- Fixed: a ragged doc comment.
- Not acted on: `SnapshotWriter.finish()` and `verifyCopy` read whole files, up to the 32 MiB per-file cap, on the
  reader thread. The milestone's one-chunk rule covers the write-and-hash step. A refusal racing the deadline can send
  two refusal frames, which is harmless.
- `adr-impact` found no conflict. It noted that the ADR candidate "a file a program names reaches uniterm only through
  a read with the program's own access" is recorded as Declined in UTERM-034 and as Waits in UTERM-057. That is for the
  user to reconcile.

### Bugs

- Closed: `spec/bugs/20261122-package-snapshot-opens-program-chosen-folder.md` and
  `spec/bugs/20261123-package-admission-read-has-no-bound.md`.
- The implementer's first build used a made-up scratch path. It left `.build-swiftpm-unknown/` in the repo root,
  holding a nested ZIPFoundation `.git` that the sandbox could not remove. Git does not list it. The user can delete
  it.

### Left to the user

On a Mac where uniterm holds a Documents grant, run a package in Documents from a program started outside uniterm. The
read must be refused, or the privacy prompt must name the launching program, not uniterm.

## Row review: UTERM-057 M1

The holistic review found no blocking defects. It confirmed several things:

- One `readChunks` core and one send path serve both the file and the package.
- No doc describes the old package read.
- `uniterm controller sign` still works over the shared reader.
- Every package valid before still runs.

Fixed, in "Tidy UTERM-057's leftovers after the row review":

- The `snapshot` doc on the run omitted Janet package runs.
- `MachOLoadCheck.check(entry:files:)` and `PackageManifest.totalBytes` are now internal, since only tests read them.
  `PackageReceiver.manifest` had no reader at all and is gone.
- The command reads the whole package before it connects, like the declared-file command. With the app down, a read
  error is reported before "app not running". This is now a run best guess in the Decision Log.
- The two closed bug files had their header order and line widths fixed.

Not acted on: the fuzz test covers mutated count tables only, not `checkAnnounced` or a mutated stream through the
reader. Deterministic protocol tests cover those. This meets the plan's fuzz intent.

`adr-impact` found no conflict across the range. It raised one ADVISORY. ADR-14 C2 says "uniterm itself snapshots
and verifies the script and every file its package declares", and a Janet package now runs from the verified bytes
with no snapshot. The proposal's settled design chose this, and its ADR Deviations section says none. The user decides
whether C2 needs an amendment.

Checks: `make fmt-check lint check` and `proposals.py check` pass. `make test-package-select` ran MachOLoadCheckTests,
ControllerFormatFuzzTests, PackageProtocolTests, ControllerSnapshotTests, and PackageSourceTests: 36 tests, 0 failures.
