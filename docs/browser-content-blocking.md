# Browser Content Blocking

The browser can block requests with WebKit content rule lists. A list is a JSON file in WebKit's content
blocker format. This page covers the lists, the per-tab switch, and when a change takes effect.

## The list manager

Open Window > Content Blocking Lists. The window shows each imported list with its name, rule count, size, and
status. Import adds a list from a file. Subscribe adds a list from a web address. Remove deletes the selected
list.

- A WebKit JSON list is imported as it is. uniterm checks that it is JSON and that each rule has a trigger and an
  action. WebKit then compiles it. A list that fails either step shows a reason and changes nothing.
- A filter list in text is converted first. See "Filter lists" below. A web page or a binary file is refused by
  name, and adds no row.
- A list can hold up to 8 MiB and 150,000 rules. The manager holds up to 16 lists and 32 MiB in total. The
  starter list counts toward both totals, so you can import 15 lists and about 24.3 MiB of your own.
- The lists belong to the browser, not to a pane. A list imported in one pane applies to every pane on its next
  load. Clearing website data leaves the lists in place.
- The imported file is kept, so a list can be compiled again. A compiled list is reused after a relaunch.

## Subscriptions

A subscription is a WebKit JSON list, or a filter list in text, that uniterm fetches from a web address and keeps up to date. Choose
Subscribe, type the address, and uniterm fetches the list, checks it, and compiles it. A list that fails any step
adds no row.

- Only https addresses are taken. An address with a user name or password is refused. A redirect must stay on
  https, and at most five are followed.
- uniterm checks again once a day while it runs. It also checks once when a check is due after it starts, or after
  the Mac wakes. A check that is not due waits.
- A check asks the server only whether the list changed, when the last accepted version has an entity tag or a
  modified date. A server that answers "not modified" for a list uniterm does not hold is an error.
- A new list is checked and compiled before it replaces the old one. A list that fails to download, to check, or
  to compile leaves the last working rules in force, with their entity tag and modified date as they were.
- A tab takes a new list when it next loads. A check never changes a page on screen, and it never visits a tab.
- After a failure the next attempt waits 1, 2, 4, 8, and 16 hours, then a day. A server's `Retry-After` can make
  the wait longer, up to 7 days, and never shorter. The wait holds across a relaunch.
- A response may hold at most 8 MiB after decompression. A fetch takes at most 2 minutes. uniterm sends no cookie
  and no credential, and keeps no cache.
- The detail under the table shows the address, the last successful update, the current error, and the time of the
  next check. "Ready, update failed" means the rules still work and the last check failed.
- The old version's files are removed after the new one is in place. The manager counts the files of a version
  that is staged or left behind toward the 32 MiB total. A launch removes what no entry names.
- Removing a subscription ends a check in flight. Its answer is ignored.
- In a debug build, `UNITERM_BROWSER_SUBSCRIPTION_HTTP=loopback` also takes plain http for the loopback address.
  UI tests use it to reach their own server.

## Filter lists

A filter list is the text format that EasyList and its relatives use. Import it from a file or subscribe to it. The
manager tells the format from the first bytes. A JSON list is never converted, and a filter list is never read as
JSON.

- The conversion runs in a sandboxed helper process, `ListConverter`. The helper holds the App Sandbox and no file
  or network entitlement. It reads the text from the app and sends back WebKit JSON.
- The converted JSON takes the same path as an imported list. uniterm checks it, WebKit compiles it, and a tab
  takes it on its next load. The row shows the converted rule count and size.
- A filter the conversion cannot express is left out, and the manager counts them. Select the row to see the reason
  for each kind, with examples.
- A filter that WebKit cannot express can never make a broader block stronger. An exception that cannot be
  bounded to what it excuses drops the list's conversion, not the exception. The reason names the exception.
- Each source converts on its own. An exception in one list never lifts a block that another list makes.
- uniterm keeps the text it was given and the report of its conversion beside the converted list. A new converter
  version converts the kept text again on the next launch. When that fails, the earlier rules stay in force and the
  row says "Ready, conversion failed". A failed attempt is not repeated for a day.
- A subscription to a filter list updates like any other. A new text that does not convert leaves the last working
  rules in force.
- The helper has a time bound of 60 seconds and a footprint cap of 512 MiB. A conversion past either ends the
  helper and fails the import.
- A page exception lifts only what its options lift. `$document` lifts every rule on its pages, and only it lifts
  blocks. `$generichide` and `$elemhide` turn off hiding, and uniterm applies them to a filter that names one host.
  A hiding option on an address pattern that names no one host, such as `://localhost/`, is left out and counted, so
  those pages keep their hiding and their blocks. A `$document` pattern has to start at the scheme or a host, so an
  address that only appears in a page's query never matches.

## The starter list

uniterm ships a starter list, so a clean install blocks ads with no import. It shows first in the manager,
marked "built in". It cannot be removed. The per-tab switch turns it off for one tab like any other list.

- It is made from EasyList, the general ad list and the ad server lists, plus EasyList's adult ad lists. It
  leaves out the privacy lists, such as EasyPrivacy, and the annoyance lists.
- It holds 62,573 rules in 7.7 MiB. 56,367 block requests, 588 are exceptions, and 5,614 hide elements with plain
  CSS selectors. 158 of the filters are page exceptions, which turn the list off on some pages.
- Of 81,995 filters read, 80,556 became rules or part of a rule, and 1,439 were skipped. The report in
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

A catalog file written by a newer uniterm is not changed. The manager says so and refuses imports, subscriptions, and removals
until it runs on that version.
