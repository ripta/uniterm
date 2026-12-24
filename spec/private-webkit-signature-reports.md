# Private WebKit Signature Reports

Each row is one run of `scripts/private-webkit-signatures.sh` on a Mac. The script compares the private WebKit classes
and selectors that uniterm calls with the table in `PrivateWebKit.swift`. A row notes that a version was tried. It
turns nothing on or off.

The smoke tests in `make test-webkit-smoke` go further than a signature. Their results are in
`Packages/UnitermKit/Sources/BrowserInspector/Resources/webkit-compatibility.json`.

| Date | macOS | Build | WebKit | Architecture | Result |
|------|-------|-------|--------|--------------|--------|
| 2026-12-23 | 26.6.2 | 25G83 | 21624 (21624.5.1.11.3) | arm64 | all the same |
| 2026-12-23 | 27.0 | 26A425 | 22625 (22625.1.29.11.26) | arm64 | all the same |
| 2026-12-23 | 27.3.1 | 26C91 | 22626 (22626.1.17.11.7) | arm64 | all the same |
