# Writer brief

Fill in the bracketed parts and send it to one `general-purpose` agent per group.

---

You are writing step-by-step manual test guides ("hand checks") for uniterm, a macOS terminal app at
`/Users/ripta/projects/uniterm`. Human testers will follow them in the running app and record a verdict in an
offline HTML runner. Testers build from their own clone with `scripts/launch.sh`, which builds once and runs every check
from a copy of that build at `.build/hand-checks/_app/uniterm.app`.

Read the contract first: `[bundle]/CONTRACT.md`. Write every file under `[bundle]`, following it exactly:

- one `checks/<id>/check.json` per check
- fixtures under `fixtures/<area>/`
- helper scripts under `scripts/<area>/`

Do not write GUIDE.md; `tools/build.py` generates it. You may call `build.py`'s `validate()` on your own checks, but
do not run the full build. Do not edit anything in the repo, and do not commit. Do not launch the app. Take every menu
title, command name, shortcut, setting label, and message text from the source code (`App/`,
`Packages/UnitermKit/Sources/`) and the proposals.

Your scope: [proposal ids and titles]. These are the candidates and where they come from:

[For each candidate: the milestone, the item as written, its source by file and line, and its bucket: no-record or
partial. For partial, the evidence of what was already covered.]

[For a check carried over from an earlier bundle: "Re-verify `<path>/check.json` against current code and keep what
still holds."]

Rules:

- Read the Decision Log and any later proposal that superseded part of this one. Expected results describe current
  intended behavior, not superseded text.
- When code and proposal disagree, do not pick one silently. Report it as a candidate bug.
- If an item is obsolete or provably done, write no check for it, and report it with file and line evidence.
- Split items into separate checks when they could pass or fail independently.
- You provide the test environment. Never tell a tester to find, pick, or bring a website, a page, or an account, and
  never point a check at a third party's page. Ship synthetic pages and a helper that serves them on `127.0.0.1`. See
  "The bundle provides the whole test environment" in the contract. An item written as "on a real site" still gets a
  bundled site. When no bundled site can stand in for it, write no check, and report why.
- Anything that can be automated is automated. A hand check is only for what needs real hardware, VoiceOver, a
  Keychain prompt, Finder or Spotlight, or the feel of a gesture. When an item's result is file contents,
  process state, an exit status, or something accessibility can read, write no hand check for it. Report it as an
  item for an automated test, with the test you would write. A UI test's clicks and key presses go through the window
  server, so "a test can only build the event" is true of package tests, not of UI tests.
- A look that needs no special hardware is a screenshot review, not a hand check. Write a `"kind": "review"` entry per
  the contract, and report the UI test that would keep its screenshots. Do not judge the look yourself.
- Never check a dependency's own behavior, such as whether WebKit counts a page secure or how MapKit draws tiles.
  Check only what uniterm does with it.
- No step asks a person to act within a time limit or to race the app. A helper script does any timed part, in one
  command, and prints what the person needs to see.
- Keep the setup to one terminal tab where you can. A helper script that plants state does it in one step.
- Expected results are things a person can see or hear, stated so that two testers would agree. Attach each one to
  the step after which the tester sees it, per the contract. Testers tick them as they go, because later steps often
  clear the evidence away.
- A helper or step that names the app uses `.build/hand-checks/_app/uniterm.app`, or `$UHC_APP` inside uniterm.
- Fixtures are synthetic. Ship the generated file and its generator. Keep each under 2 MB.
- A helper that talks to the app uses `UHC_SOCKET_DIR` and `$UHC_STATE/app.pid`. The socket is `<pid>.sock`. A
  helper that signals the app reads `app.pid`, and never matches processes by name.

When done, reply with:

- the check ids you wrote, with each one's bucket
- the fixtures and scripts, with sizes
- any item you judged obsolete or already done, with evidence
- every candidate bug, with file and line
- every UI name or behavior you could not confirm in code
