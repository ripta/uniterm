# Browser Content Blocking

The browser can block requests with WebKit content rule lists. A list is a JSON file in WebKit's content
blocker format. This page covers the lists, the per-tab switch, and when a change takes effect.

## The list manager

Open Window > Content Blocking Lists. The window shows each imported list with its name, rule count, size, and
status. Import adds a list from a file. Remove deletes the selected list.

- A list is imported as it is. uniterm checks that it is JSON and that each rule has a trigger and an action.
  WebKit then compiles it. A list that fails either step shows a reason and changes nothing.
- A list can hold up to 8 MiB and 150,000 rules. The manager holds up to 16 lists and 32 MiB in total. The
  starter list counts toward both totals, so you can import 15 lists and about 24.5 MiB of your own.
- The lists belong to the browser, not to a pane. A list imported in one pane applies to every pane on its next
  load. Clearing website data leaves the lists in place.
- The imported file is kept, so a list can be compiled again. A compiled list is reused after a relaunch.

## The starter list

uniterm ships a starter list, so a clean install blocks ads with no import. It shows first in the manager,
marked "built in". It cannot be removed. The per-tab switch turns it off for one tab like any other list.

- It is made from EasyList, the general ad list and the ad server lists, plus EasyList's adult ad lists. It
  leaves out the privacy lists, such as EasyPrivacy, and the annoyance lists.
- It holds 62,574 rules in 7.5 MiB. 56,367 block requests, 588 are exceptions, 5,616 hide elements with plain
  CSS selectors, and 3 are page exceptions.
- Of 81,995 filters read, 80,560 became rules or part of a rule, and 1,435 were skipped. The report in
  `ThirdParty/easylist/CONVERSION-REPORT.txt` lists each reason. The largest are domains that WebKit cannot
  match, extended selectors such as `#?#`, and regular expression filters.
- It works through the same compile and activation path as an imported list, and both can be active at once. An
  exception in the starter list covers only the starter list's own blocks.
- It is compiled on first launch. That takes about 2 seconds in the background, and the first page load in a tab
  waits for it. A relaunch reuses the compiled copy until the shipped list changes.
- The list is generated offline by `make starter-list` from the snapshot named in `starter-list.pin`. The
  converter is `EasyListConversion`. The pin holds the snapshot, the hash of each input, the converter version,
  its options, and the hash of the output.
- EasyList is licensed CC BY-SA 3.0, which uniterm chose from the licence page's dual licence. The licence
  and attribution ship in the app's licence folder. The starter list's terms are separate from uniterm's own.
- In a debug build, `UNITERM_BROWSER_STARTER_LIST=off` leaves the list out. UI tests set it, so they never wait
  for the compile.

## The per-tab switch

Each tab has a shield button in its toolbar. It shows whether blocking is on for that tab. The Browser menu has
the same switch as Toggle Content Blocking in This Tab.

- The switch lasts as long as the tab. A new tab and a pop-up start with blocking on.
- Switching does not touch the page on screen. Reload the page, or go to another address, to apply the choice.
- Other tabs keep their own choice.

## What a list cannot stop

Lists take effect when a page's main response is allowed. The request for the page's own address is already sent
by then. A rule never stops a page from loading as the top document, whether it is the first load in a tab, a
later one such as a clicked link, or a pop-up. It stops what the page then asks for, such as images, scripts, and
frames. A rule that names child-frame documents blocks the frame it matches. A WebKit JSON list cannot block a
whole page from loading as the top document, because uniterm ends each compiled list with a rule that lets
top-frame documents through. Turning blocking off for a tab changes only the next load, never the page on screen.

## The first load

The first load in a tab waits for the lists to be ready, for up to 10 seconds. If a list could not be prepared,
the tab says so and does not load the page. Loading again tries the list again, and a catalog file that could not
be read is read again. Turn blocking off for the tab to load without it. A link to another place in the page
you are on does not wait for the lists.

## A catalog from a newer uniterm

A catalog file written by a newer uniterm is not changed. The manager says so and refuses imports and removals
until it runs on that version.
