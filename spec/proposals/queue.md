# Queue

| Milestones | Depends on | Note |
|------------|------------|------|
| UTERM-085 M1-M6 | None | |
| UTERM-087 M1-M2 | None | Probes and the empty applet. Split so the probe results are read before the listing is built. The network share probes need a share, and the folder permission probe may need someone to see a prompt |
| UTERM-087 M3-M6 | UTERM-087 M2 | A browsing explorer: listing, navigation, tabs, and refresh. Nothing in it changes a file |
| UTERM-087 M7-M8 | UTERM-087 M6 | Folder routing and dragging out. Split from the rows that write files |
| UTERM-087 M9 | UTERM-087 M8 | Moves, the first change to a user's files, so it gets a review of its own |
| UTERM-087 M10-M12 | UTERM-087 M9 | Copies, progress, and the close that waits. Kept together, since M10 alone would let a close or quit cut a copy off with no wait |
| UTERM-087 M13-M15 | UTERM-087 M12 | File promises, rename, Trash, Undo, and docs. Undo covers the moves and copies of earlier rows |
| UTERM-087 M16 | UTERM-087 M15 | The user's own check in the running app. It advances when the user reports the check |
| UTERM-060 M5 | UTERM-060 M2 | Needs a Cmd-T stall with recording on, seen in an ordinary run. No run repeats the shortcut test to find one. `make ci-waiting-evidence` reports a CI failure of it |
| UTERM-086 M1-M6 | None | |
