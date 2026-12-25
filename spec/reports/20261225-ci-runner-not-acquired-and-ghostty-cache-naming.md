# CI failed on `main` with no runner, and how to name a copy of the Zig package cache

<!-- session-report owner: b9f84079-4846-4c4c-8106-d29ae3c17482 -->

Date: 2026-12-25. Trigger: attempt 1 of CI run
<https://github.com/space-armada/uniterm/actions/runs/51792606702/attempts/1> on `main` failed. A local tar copy of Zig's
package cache also needed a name that says which build it belongs to.

## Verdict

- **CI failure: nothing was broken.** GitHub never gave the `ghostty-offline` job a runner. Attempt 2 passed. Closed.
- **Cache copy name: use the Ghostty cache input hash,** not the Ghostty commit alone. At commit `479029ac` the name is
  `ghostty-zig-packages-8b87d443b545.tar`. Answered.
- **A stale code comment was found and fixed.** It left the patches out of the local artifact key. Fixed, not pushed.

Source references are pinned to commit
[`479029ac`](https://github.com/space-armada/uniterm/commit/479029acf2653ca029e8f74964786f1b6601f8f7).

## Prerequisites

- A checkout of `space-armada/uniterm` at that commit, with one completed `make ghostty`. Commands run from the repo
  root on macOS.
- `gh`, logged in with read access to the repo's Actions runs and caches.
- `xxd` and `shasum`.

GitHub expires run logs and evicts caches, so the CI commands below stop working after a while.

## CI failure

### Findings

List the jobs of attempt 1:

```sh
gh api repos/space-armada/uniterm/actions/runs/51792606702/attempts/1/jobs \
  --jq '.jobs[]|{name,id,conclusion,started_at,completed_at,runner_name,steps:(.steps|length)}'
```

The failed job's row, id 160117412446:

```json
{"name":"ghostty-offline","conclusion":"cancelled","started_at":"2026-12-25T13:30:31Z",
 "completed_at":"2026-12-25T13:45:33Z","runner_name":"","steps":0}
```

Read that job's annotations:

```sh
gh api repos/space-armada/uniterm/check-runs/160117412446/annotations --jq '.[].message'
```

```text
The job was not acquired by Runner of type hosted even after multiple attempts
Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times.
```

Read the failing log of the `ci` job, which only gathers the other jobs' results:

```sh
gh run view 51792606702 --attempt 1 -R space-armada/uniterm --log-failed
```

```text
GHOSTTY_OFFLINE_RESULT: abandoned
The ghostty-offline job's result is 'abandoned', and this change needs 'success'.
```

In attempt 1, `changes` and `swiftpm` succeeded, and `package` and `app` were skipped.

### Causal chain

```mermaid
flowchart LR
  A[13:30:31 UTC: ghostty-offline queued for a macOS arm64 runner] --> B[13:45:33: no runner took it, job cancelled with 0 steps]
  B --> C[13:45:46: ci job sees result 'abandoned' and fails]
  C --> D[Run marked failed]
```

### Attempt 2

```sh
gh run view 51792606702 --attempt 2 -R space-armada/uniterm --log
```

The `ghostty-offline` job ran from 20:20:14 to 20:20:26 UTC and did not rebuild Ghostty:

```text
Cache hit for: ghostty-offline-proven-ARM64-macos26-20261215.0569.1-18ca11d24276f686
Cache hit for: ghostty-ARM64-8b87d443b54561b68e63cab8fde6b6897bee0ce0d529a04c054acbcaf13d84a0
An earlier run proved ghostty-offline-proven-ARM64-macos26-20261215.0569.1-18ca11d24276f686, so the rebuild is skipped.
```

List the saved caches:

```sh
gh cache list -R space-armada/uniterm --key ghostty- --limit 20 --json key,ref,createdAt,sizeInBytes
```

Both entries above existed on `refs/heads/main` before the run started. The proof entry was created at 05:53:15 UTC and
the Ghostty cache at 05:53:25 UTC.

Rerunning was the right response. This repo's `CLAUDE.md` says a job that never ran gets a rerun. It is not a flaky
test, so nothing was logged as one. A local copy of the package cache would have changed nothing, since no step ran.

## Naming a copy of the Zig package cache

The copy was made this way:

```sh
tar -cf ghostty-zig-packages.tar -C .cache/ghostty/zig-global p
```

Its SHA-256 was recorded as `29c1454f4db51854f026bf4fa0d0f4c3c2b5b0f9b29ccfbba730c7f9b95bc252`. That figure was not
rechecked, because the file was no longer in the repo root when this report was written. It checks that one copy is
intact. It is not the hash in CI's cache key, which covers the build's inputs.

### The input hash

CI's key uses `hashFiles` over `ghostty.pin`, `scripts/build-ghostty.sh`, and the patches
([action.yml line 49](https://github.com/space-armada/uniterm/blob/479029acf2653ca029e8f74964786f1b6601f8f7/.github/actions/macos-setup/action.yml#L49)).
This reproduces it, hashing each file and then the joined raw digests:

```sh
{ for f in ghostty.pin scripts/build-ghostty.sh ThirdParty/ghostty-patches/*.patch; do
    shasum -a 256 < "$f" | cut -d' ' -f1 | xxd -r -p
  done; } | shasum -a 256
```

```text
8b87d443b54561b68e63cab8fde6b6897bee0ce0d529a04c054acbcaf13d84a0
```

It equals the suffix of the `main` cache key above.

### Why the Ghostty commit alone is not enough

- Zig fetches a lazy dependency only when the build asks for it. Ghostty's root `build.zig.zon` has 55 lines with
  `lazy = true`:

  ```sh
  tar -xzOf .cache/ghostty/dl/83fb95624b0439ee660c2679b43b38c8b63769cd.tar.gz '*/build.zig.zon' | grep -c 'lazy = true'
  ```

- The build options decide some of those requests. Ghostty's `src/build/SharedDeps.zig` requests `sentry` only when the
  `sentry` option is on. The build passes `-Dsentry=false`
  ([line 134](https://github.com/space-armada/uniterm/blob/479029acf2653ca029e8f74964786f1b6601f8f7/scripts/build-ghostty.sh#L134)).
- No current patch changes a `.zon` file. A later one could. This prints nothing:

  ```sh
  grep -lE '^\+\+\+ .*\.zon' ThirdParty/ghostty-patches/*.patch
  ```

- `ghostty.pin` sets the Zig version separately from the commit.

The input hash covers the pin, the build script, and every patch. It also changes on edits that do not affect the
packages. A usable copy then looks outdated, which is safer than an incomplete copy looking current.

The name records the inputs, not the contents. The package cache accumulates across builds. `ls .cache/ghostty/zig-global/p`
shows both `uucode-0.1.0` and `uucode-0.2.0` entries, for example.

To restore a copy:

```sh
mkdir -p .cache/ghostty/zig-global
tar -xf ghostty-zig-packages-8b87d443b545.tar -C .cache/ghostty/zig-global
```

`make clean` keeps `.cache/ghostty`, so the copy only matters as a backup against that folder or a package host going
away.

## The stale comment

The header of `scripts/build-ghostty.sh` listed the parts of the local artifact key and left out the patches
([line 25](https://github.com/space-armada/uniterm/blob/479029acf2653ca029e8f74964786f1b6601f8f7/scripts/build-ghostty.sh#L25)).
The code appends a patch digest
([line 160](https://github.com/space-armada/uniterm/blob/479029acf2653ca029e8f74964786f1b6601f8f7/scripts/build-ghostty.sh#L160)).
The commit "scripts: name the patches in the Ghostty artifact key comment" fixes it. No test covers a comment.
`bash -n` passed, and `scripts/build-ghostty.sh path` printed the same directory as before.

The fix has a side effect. The build script is one of the hashed inputs, so the input hash at the fix commit is
`2bb7ef1ca6ce94d96a556e8cfcf8448d3927ca25ce688cc99e8c799e5413e2d7`. The local artifact key does not change.

## Not confirmed

- When the fix reaches CI, the Ghostty cache key and the offline proof key should both miss once. The cache should then
  restore an older entry and rebuild. This follows from the workflow files and has not been observed.
- The restore commands above have not been run.

## Status

- Changed: one comment in `scripts/build-ghostty.sh`, committed locally on `main` and not pushed.
- Analysis only: everything else. No CI setting, cache, or test changed.
- Open: nothing needs action. A copy named `8b87d443b545` stays correct for builds from commit `479029ac`.
