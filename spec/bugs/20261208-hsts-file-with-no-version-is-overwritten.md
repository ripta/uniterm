# An HSTS file with no version is overwritten, and version 0 reads as newer

**Status:** open
**Validation:** not confirmed by a run; traced through the code

## Observed

A `Browser/hsts.json` with no `version` member starts an empty list, and the next recorded host overwrites the file. A
file at version 0 is treated as written by a newer build. It stays untouched, and the list is never saved.

## Cause

`HSTSStore.load` in `Sources/BrowserModel/HSTSStore.swift` decodes a `Header` first. A missing `version` throws, and
the `catch` returns an empty list with `isNewer` false, so `persist()` writes over the file. The guard
`header.version == currentVersion` sends every other number, lower ones included, down the newer-file path.

## Repro

1. Write `{"list":{"entries":{}}}` to `hsts.json`, start the app, and visit an HTTPS host that sends the header.
   Expected: the file is kept aside or left alone. Actual, by the trace: it is overwritten.
2. Write `{"version":0,"list":{"entries":{}}}`, start the app, and visit the same host. Expected: one stated behavior
   for an older file. Actual, by the trace: the log says the file stays untouched as newer, and nothing is saved.

## Fix

Pin one behavior for each case, with a test. UTERM-072 M1 carries the check. Which behavior an older version gets is a
design call: read it, or keep it aside. UTERM-072's open question "How builds without this reader share the file"
holds it.
