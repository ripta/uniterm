# The WebKit compatibility record covers macOS 26.6.2 only

**Status:** open

## Observed

On macOS 26.7.4 and 27.3, the private browser features are off: the console watch, the debugger, network read and
control, and the others the record gates. A program's `watch-console` there is refused as unsupported.

Before "Call into the hidden inspector page so WebKit keeps it running", the record held an entry for each of those
builds, made on 2026-12-20.

## Cause

That change is to the `BrowserInspector` sources, so the adapter revision changed. A smoke run drops every entry made
at another revision. The run was made in the `uniterm-ui` VM, which is on 26.6.2 (25G83). No VM for 26.7.4 (25G429)
or 27.3 (26C62) is on the machine that made it.

## Repro

Read `Packages/UnitermKit/Sources/BrowserInspector/Resources/webkit-compatibility.json`. It holds one entry, for
25G83.

## Fix

Run `make test-webkit-smoke` on 26.7.4 and on 27.3, and commit the record. Each needs a VM on that build. A new VM is
about a 27 GB download.

The 27.3 entry recorded the raw inspector as failing. See
[20261220-the-raw-inspector-is-off-on-macos-27-3](20261220-the-raw-inspector-is-off-on-macos-27-3.md).
