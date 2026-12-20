# Opening Many PDFs Uses Up the Process's Dispatch Threads

**Status:** fixed 2026-12-19
**Fixed:** 2026-12-19
**Validation:** confirmed in PDFKit and in the package tests; not seen in the app

## Observed

With 64 or more PDFs open, every piece of background work in the process that needs a dispatch thread stops for good.
The main thread then hangs when it waits for such work. The package tests hung this way on CI, in a test that opens no
PDF.

The app shows PDFs through the same view, so that many open PDF tabs would have done the same to uniterm.

## Cause

`PDFView` sends each page that shows to Vision for text recognition, from `-[PDFView visiblePagesChanged:]`. Each request
blocks a dispatch thread in PDFKit and another in Vision, and neither is let go. Enough of them leave dispatch no thread to
give out.

## Repro

A program opens N windows, each with a `PDFView` on a one-page scanned PDF. It then asks the global queue for an answer.

| Documents | Threads after 15 s | Queue answered |
|---|---|---|
| 16 | 46 | yes |
| 40 | 86 | yes |
| 64 | 133 | never |
| 100 | 170 | never |
| 100, page analysis off | 4 | yes |

Measured on macOS 27. The CI run was on macOS 26.7.3.

## Fix

"Keep PDFKit from using up the app's dispatch threads". The text viewer's PDF view turns page analysis off.

- PDFKit has no public setting for it. The view checks that the private key `documentAnalysisEnabled` exists before it sets
  it. A macOS release without the key leaves PDFKit's default, and `PDFPageAnalysisTests` then fails.
- The analysis is what could make text in a scanned PDF selectable. In the repro it never produced text with the default
  setting, so nothing was seen to be lost.
