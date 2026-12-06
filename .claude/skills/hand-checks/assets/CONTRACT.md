# Hand-check bundle contract

This is the working contract for whoever writes checks into this bundle. It is not shipped to testers.

## Layout

```
bundle/
  index.html            the offline runner (coordinator writes it)
  checks.js             generated from checks/*/check.json by tools/build.py
  stamp.js              appended by scripts/launch.sh on each launch
  README.md             tester instructions (coordinator writes it)
  checks/<id>/check.json   one check, the single source of truth
  checks/<id>/GUIDE.md     generated from check.json, never hand-edited
  reviews/<id>/*.png       screenshots a UI test kept, copied in by tools/collect-reviews.py
  tools/collect-reviews.py copies review screenshots out of an .xcresult
  fixtures/<area>/...      synthetic files the checks use
  scripts/launch.sh        builds and launches uniterm for a check (coordinator writes it)
  scripts/<area>/...       helper scripts a check runs (servers, drivers, crash senders)
  tools/build.py           generator (coordinator writes it)
```

`<area>` is the proposal id in lowercase, such as `uterm-005`.

## Check ids

`<proposal>-<milestone>-<slug>`, lowercase, such as `uterm-005-m2-mixed-content-warning`. The slug is 2 to 5 words.

## check.json

```json
{
  "id": "uterm-005-m2-mixed-content-warning",
  "proposal": "UTERM-005",
  "proposalTitle": "WebKit browser applet",
  "milestone": "M2",
  "milestoneTitle": "Security indicator",
  "title": "An HTTPS page that loads insecure content shows the warning",
  "source": "spec/proposals/UTERM-005-browser-applet.md, M2 As built",
  "status": "no-record",
  "goal": "One or two sentences: what this check proves and why no automated test proves it.",
  "needs": ["network"],
  "launch": "isolated",
  "setup": ["Run `scripts/launch.sh uterm-005-m2-mixed-content-warning` from the repo root."],
  "steps": ["Numbered steps, one action each."],
  "expected": [
    {"text": "An observable result the tester can tick yes or no, right after step 2.", "step": 2},
    "A result the tester can only judge once every step is done."
  ],
  "cleanup": ["Optional."],
  "notes": "Optional. Caveats, known limits, what a fail usually looks like.",
  "fixtures": ["fixtures/uterm-005/mixed.html"]
}
```

- `status` is `no-record` or `partial`. For `partial`, `notes` says what was already checked and when.
- `needs` uses this vocabulary only: `network`, `second-display`, `physical-mouse`, `trackpad`, `voiceover`,
  `ssh-host`, `docker`, `finder`, `keychain`, `xcode`, `pages`. An empty list means a plain Mac.
- The bundle provides the whole test environment. A check never asks the tester to find, pick, or bring a website, a
  page, or an account, and it never depends on a third party's page. Such a page can change or refuse the app, and
  then the tester is testing that site, not uniterm. A check that needs a site ships it: synthetic pages under
  `fixtures/<area>/` and a helper under `scripts/<area>/` that serves them on `127.0.0.1` and prints the address to
  open. A flow that crosses sites, such as a sign-in, ships both sides on two loopback origins. `network` is only for
  a service uniterm itself calls, such as map tiles.
- `launch` is one of:
  - `isolated`: a throwaway state folder, wiped on each launch.
  - `isolated-persistent`: a state folder kept across launches of the same check, for relaunch and restore checks.
    `scripts/launch.sh <id> --fresh` wipes it.
  - `real`: the tester's real settings, layout, and browser store. Use only when the check cannot work isolated, such
    as Finder, the Dock, or Spotlight starting the app. `notes` must say why.
  - `none`: no app launch, such as the Xcode cold-checkout check.
- Text fields take a small markdown subset: `` `code` ``, `**bold**`, and `[text](url)`. Nothing else.
- Steps never say "verify it looks right". Each expected item is something a person can see or hear, stated
  plainly enough that two testers would agree.
- Attach each expected item to the step after which the tester can see it, as `{"text": ..., "step": N}` with a
  1-based step number. The runner shows it right under that step, because a later step often clears the evidence
  away, such as clearing the screen, closing a pane, or quitting the app. An item that spans several steps names the
  last of them. Leave an item a plain string only when it can be judged only once every step is done, such as
  "Across every step, ..." or "No crash report appeared".
- Never reorder or reword the `expected` items of a check carried over from an earlier bundle. Testers' ticks are
  stored by each item's place in the list, so a reorder moves a tick onto another item. Add a new item at the end.
- Name every menu item, command, shortcut, and setting exactly as the code spells it. Read the source to get it.

## Screenshot reviews

A look that needs no special hardware is not a hand check. A UI test drives the app into the state, keeps
screenshots, and a person judges them in the runner with **Looks good** or **Needs changes** and a comment. The
person never repeats the steps. The agent that writes the test makes no judgment of the look either.

```json
{
  "id": "uterm-005-m7-stopped-message-look",
  "kind": "review",
  "proposal": "UTERM-005",
  "proposalTitle": "WebKit browser applet",
  "milestone": "M7",
  "milestoneTitle": "Web content failure",
  "title": "The message for a stopped page",
  "source": "spec/proposals/UTERM-005-browser-applet.md, M7 As built",
  "goal": "What the screenshots show, in a sentence or two.",
  "look": ["What the design intends, one point per line, so the reader knows what to look for."],
  "screenshots": [
    {"name": "light-wide", "caption": "Light, a wide pane."},
    {"name": "dark-narrow", "caption": "Dark, the narrowest pane."}
  ],
  "test": "BrowserUITests/testStoppedPageMessageForReview",
  "notes": "Optional."
}
```

- `kind` is `review`. A plain check may leave `kind` out, or set it to `check`.
- `screenshots` names each screenshot, in lowercase letters, digits, and dashes, with a caption that says the state.
- `test` names the UI test that takes them, as `Class/method`, so a rerun is one `make test-app-select`.
- The UI test calls `keepForReview(element, check: "<id>", name: "<name>")` once per screenshot. It screenshots
  uniterm's own element, never the screen.
- `tools/collect-reviews.py` copies the screenshots of passing tests to `reviews/<id>/<name>.png` with a
  `manifest.json` that stamps the commit. It takes a review only when every screenshot it lists is there.
- `look` states intent, never a verdict. It says "the heading is heavier than the reason", not "it looks good".

## scripts/launch.sh

Testers run it from the root of a uniterm checkout. It never assumes the bundle sits inside the repo.

```
<bundle>/scripts/launch.sh <check-id> [--fresh] [--build] [--env KEY=VALUE]... [-- <app args>]
```

- It builds once with `make build`, which is the Debug configuration. Debug builds honor the isolation variables.
  It copies the app to `.build/hand-checks/_app/uniterm.app` with a record of the commit it came from, and every
  later launch reuses that copy. It builds again only when the copy is missing or the tester passes `--build`.
  `--no-build` is still accepted, for older guides: it never builds.
- The copy is the app every check runs. A helper or a step that names the app uses
  `.build/hand-checks/_app/uniterm.app`, or `$UHC_APP` inside uniterm, never `.build/DerivedData/...`. Another
  `make build` in the checkout replaces the DerivedData app but never the copy.
- It stamps the build (the copy's commit, branch, and dirty count, plus the macOS version) into `<bundle>/stamp.js`.
- For `isolated` and `isolated-persistent`, it sets, under `.build/hand-checks/<check-id>/`:
  `UNITERM_DEFAULTS_PATH`, `UNITERM_TERMINAL_DIR`, `UNITERM_LAYOUT_DIR`, `UNITERM_BROWSER_DIR`,
  `UNITERM_CONTROLLER_RUNS_DIR`, `UNITERM_CONTROLLER_POLICY_DIR`, and `UNITERM_SENT_DIR`. It sets `UNITERM_SCRIPT_DIR`
  to a short folder under `/tmp`. It does not set `UNITERM_BROWSER_STORE`, so the browser store is the real one
  unless a check passes `--env UNITERM_BROWSER_STORE=memory`.
- It exports `UHC_CHECK=<check-id>`, `UHC_BUNDLE=<bundle path>`, `UHC_STATE=<state folder>`, `UHC_APP=<the app copy>`, and for isolated launches `UHC_SOCKET_DIR=<the /tmp/uhc-* script folder>`, so a shell inside
  uniterm can reach the fixtures as `$UHC_BUNDLE/fixtures/...`. The app scrubs `UNITERM_` variables from what its
  shells inherit, so helpers must use the `UHC_` names.
- It writes the app's pid to `<state folder>/app.pid` and to `<bundle>/.last-launch-pid`. A helper that signals the app
  reads one of these. It never matches processes by name.
- It runs the app binary in the foreground, so the terminal that launched it shows logs and any crash. Quitting the
  app ends the script.
- A seed of settings goes in with `--env UNITERM_DEFAULTS_SEED='{"key":"value"}'`.

A check that needs a second instance, a crash, or a relaunch says so in its steps. A second `launch.sh` with the same
id in another terminal tab shares the state folder.

## Fixtures

- Synthetic content only. No real names, hosts, paths, credentials, or photos of people. This covers fixtures, not
  review screenshots, which may show the user's account name, machine name, and home paths.
- Ship generated files, and keep the generator beside them as `make-<name>.sh` or `.py`, runnable from any directory.
- Keep each file small. A fixture over 2 MB needs a reason in the check's `notes`.
- A helper script resolves its own folder with `"$(cd "$(dirname "$0")" && pwd)"`, never `pwd`.
