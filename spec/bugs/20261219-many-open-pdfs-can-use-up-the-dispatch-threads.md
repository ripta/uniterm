# Opening Many PDFs at Once Can Use Up the Process's Dispatch Threads

**Status:** open
**Validation:** not confirmed in the app; seen once in the package tests on CI. The Mac that filed it has no Xcode

## Observed

The package test process stopped making progress after its text viewer tests opened many PDFs in about a minute. PDFKit's
form-field search held 64 dispatch threads, and the Vision jobs it started held 64 more. That is the process's limit. The
main thread then waited forever for a thread it needed.

The app loads PDFs through the same view. A user or a script that opens many PDF tabs in a short time may freeze
uniterm the same way. Nobody has seen that.

## Cause

- `PDFLoading.document(from:)` builds each `PDFDocument`, and `DropThroughPDFView` in `TextViewerView.swift` shows it.
- PDFKit then runs its own search for form fields on `PDFKit.PDFDocument.formFillingQueue`, one queue per document. Each
  calls Vision synchronously, and blocks a dispatch thread while it waits.
- The viewer is read-only and locks every field that takes input, so it has no use for that search.
- What starts the search is not checked: making the document, showing it in a view, or reading its annotations.

The evidence is in `spec/flaky-tests.md`, under "Package tests past the 120 s limit, with every dispatch thread blocked
under PDFKit and Vision".

## Repro

None yet. To try: open 64 or more PDFs as tabs in a text viewer pane within a few seconds, then sample uniterm.

- Expected: every PDF shows, and the app keeps answering.
- Feared: the sample shows "Dispatch Thread Soft Limit", with threads on `PDFKit.PDFDocument.formFillingQueue`.

## Fix

Find what starts the search first. Then one of these, which is a design call:

- Stop PDFKit from searching at all, if a public setting or an override does it. This is the complete fix.
- Bound how many PDFs load at once, so the searches can never hold every thread. Closed and hidden tabs may still hold
  searches that have not ended.
