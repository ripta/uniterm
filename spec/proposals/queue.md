# Queue

| Milestones | Depends on | Note |
|------------|------------|------|
| UTERM-089 M1-M9 | None | Every milestone an agent can build. M10 is a row of its own, since it needs the user |
| UTERM-088 M1-M3 | None | The selection, the nightly run, and both test maps. M4 is a row of its own, since it needs time on CI and the user |
| UTERM-088 M4 | UTERM-088 M3 | Needs 14 nightly runs and 30 merged pull requests after M3, then the user's ruling. It advances when the user reports the ruling |
| UTERM-089 M10 | UTERM-089 M9 | The user's own check of a real NAS and a real permission prompt. It advances when the user reports the check |
| UTERM-087 M9 | UTERM-087 M8 | Moves, the first change to a user's files, so it gets a review of its own |
| UTERM-087 M10-M12 | UTERM-087 M9 | Copies, progress, and the close that waits. Kept together, since M10 alone would let a close or quit cut a copy off with no wait |
| UTERM-087 M13-M15 | UTERM-087 M12 | File promises, rename, Trash, Undo, and docs. Undo covers the moves and copies of earlier rows |
| UTERM-087 M16 | UTERM-087 M15 | The user's own check in the running app. It advances when the user reports the check |
| UTERM-060 M5 | UTERM-060 M2 | Needs a Cmd-T stall with recording on, seen in an ordinary run. No run repeats the shortcut test to find one. `make ci-waiting-evidence` reports a CI failure of it |
| UTERM-086 M1-M6 | None | |
