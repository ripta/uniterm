# Queue

| Milestones | Depends on | Note |
|------------|------------|------|
| UTERM-060 M7 | UTERM-060 M6 | Split from M6: needs a CI `app` job to reach its time limit. It advances only when `make ci-waiting-evidence` reports one |
| UTERM-060 M5 | UTERM-060 M2 | Needs a Cmd-T stall with recording on, seen in an ordinary run. No run repeats the shortcut test to find one. `make ci-waiting-evidence` reports a CI failure of it |
| UTERM-082 M1-M5 | None | M6 has its own row, since it needs CI shard runs of the landed work |
| UTERM-082 M6 | UTERM-082 M5 | Split from M2-M4: needs CI shard runs of the landed M2-M4, and the run never pushes |
| UTERM-078 M1-M2 | None | |
| UTERM-080 M1-M4 | UTERM-078 M2 | M4 returns a blocked fullscreen page to its pane, so it needs the fullscreen that UTERM-078 M2 adds |
| UTERM-077 M1 | None | |
| UTERM-079 M1-M2 | None | |
| UTERM-081 M1-M2 | None | |
