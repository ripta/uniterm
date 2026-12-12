# Queue

| Milestones | Depends on | Note |
|------------|------------|------|
| UTERM-049 M1-M3 | UTERM-018 M5 | M2 routes through UTERM-018's walk when no pane takes a tab file in place. M3's program open uses UTERM-018 M5's script file open |
| UTERM-010 M1-M7 | UTERM-054 M5, UTERM-051 M2 | M1's pane screenshot check needs UTERM-054 M5's capture power for programs. M5's sidecar read uses UTERM-051 M2's off-main restore step |
| UTERM-060 M5 | UTERM-060 M2 | Needs a Cmd-T stall with recording on, seen in an ordinary run. No run repeats the shortcut test to find one. `make ci-waiting-evidence` reports a CI failure of it |
| UTERM-060 M7 | UTERM-060 M6 | Split from M6: needs a CI `app` job to reach its time limit. It advances only when `make ci-waiting-evidence` reports one |
