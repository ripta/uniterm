#!/usr/bin/env python3
"""Fails when a package test or a UI test builds a path into the repo any other way than the helper.

CI chooses the tests a change runs, and it learns which tests read a file from the literal paths passed
to RepoFile. A read it cannot see is a test a change to that file never runs. So under
Packages/UnitermKit/Tests and UITests:

- `#filePath` and `#file` appear only as the default of a `file:` parameter, `file: StaticString =
  #filePath`, and the function only hands that parameter on as a `file:` argument.
- RepoFile is only ever called with literal paths that exist in the repo. A generated read names
  inputs that exist. Nothing climbs out of what it returns, with deletingLastPathComponent or "..".
- No relative path is handed to a file API or to fopen, directly or through a name that holds it.
- No path is built from the current directory, or from the environment variables that name the repo.

A scan of text cannot see every way to a path. These are out of its sight:

- a test that walks up from its own bundle to the repo;
- a path built from pieces, or handed through a parameter, a property, or a function's result;
- a climb out of a helper's URL that another file holds, such as a test support target's constant;
- a path read by a process the test starts, from its own arguments or its working directory.

Usage: check-repo-reads.py [--self-test] [root]
"""

import contextlib
import io
import os
import re
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import swiftsrc  # noqa: E402

TREES = ("Packages/UnitermKit/Tests", "UITests")
HELPERS = ("Packages/UnitermKit/Tests/RepoFiles/RepoFiles.swift", "UITests/RepoFiles.swift")

SOURCE_PATH = re.compile(r"#file(?:Path)?\b")
DEFAULT_ARGUMENT = re.compile(r"\bfile\s*:\s*StaticString\s*=\s*$")
PATH_ARGUMENT = re.compile(r"\b(?:fileURLWithPath|filePath|atPath|contentsOfFile)\s*:\s*(?=\")")
CURRENT = r"(?:FileManager\.default\.currentDirectory(?:Path|URL)\b|getcwd\()"
FROM_CURRENT = re.compile(
    r"\b(?:fileURLWithPath|filePath)\s*:\s*" + CURRENT + r"|" + CURRENT + r"\s*(?:\+|\.appending)"
)
REPO_VARIABLE = r'"(?:SRCROOT|SOURCE_ROOT|PROJECT_DIR|GITHUB_WORKSPACE|PWD)"'
FROM_ENVIRONMENT = re.compile(r"(?:environment\[|getenv\()\s*" + REPO_VARIABLE)
# A C call that opens its first argument. A test's own open(_:) helper is common, so only open with a
# flag argument counts.
C_OPEN = re.compile(r'(?<![\w.])(?:(?:fopen|freopen|opendir)\(\s*(?=")|open\(\s*(?="[^"\n]*"\s*,\s*O_))')
HELD = r"(?:let|var)\s+(\w+)\s*(?::[^=\n{]*)?"
HELD_LITERAL = re.compile(HELD + r"=\s*(?=\")")
HELD_CURRENT = re.compile(HELD + r"=\s*" + CURRENT)
HELD_READ = re.compile(HELD + r"(?:=|\{)\s*(?:try\s+)?RepoFile\.")
CLIMB = re.compile(r"\.\s*deletingLastPathComponent\b")


def relative_literal(text, at):
    """The literal that starts at a position, when it is a path relative to the current directory."""
    literal = re.compile(swiftsrc.LITERAL).match(text, at)
    value = literal.group(1) if literal else ""
    return value if value and value != "." and not value.startswith(("/", "~", "\\(")) else ""


def handed_on(masked, position):
    """Whether the function that takes the default argument at a position only hands it on."""
    depth, at = 0, position
    while at < len(masked) and not (masked[at] == "{" and depth <= 0):
        depth += {"(": 1, ")": -1}.get(masked[at], 0)
        at += 1
    braces, start = 0, at
    while at < len(masked):
        braces += {"{": 1, "}": -1}.get(masked[at], 0)
        at += 1
        if braces == 0:
            break
    return all(
        re.search(r"\bfile\s*:\s*$", masked[: start + use.start()]) or masked[start + use.end() :].startswith(":")
        for use in re.finditer(r"\bfile\b", masked[start:at])
    )


def findings(root, relative, text):
    try:
        masked = swiftsrc.mask(text)
    except swiftsrc.Unreadable as problem:
        yield 0, f"the file cannot be read: {problem}"
        return

    for match in SOURCE_PATH.finditer(masked):
        if not DEFAULT_ARGUMENT.search(masked, 0, match.start()):
            yield match.start(), f"{match.group(0)} builds a path. Read a repo file through RepoFile."
        elif not handed_on(masked, match.end()):
            yield match.start(), "a file: default argument is only handed on to an assertion's file: argument."

    for position, kind, paths in swiftsrc.declared_reads(text, masked):
        if kind is None:
            yield position, "RepoFile is called only as RepoFile.file, .folder, or .generated with literal paths."
            continue
        for index, path in enumerate(paths):
            if path.startswith("/") or ".." in path.split("/"):
                yield position, f'"{path}" is not a path relative to the repo root.'
            elif kind == "file" and not (root / path).is_file():
                yield position, f'no file "{path}" is in the repo.'
            elif kind == "folder" and not (root / path).is_dir():
                yield position, f'no folder "{path}" is in the repo.'
            elif kind == "generated" and index and not (root / path).exists():
                yield position, f'the input "{path}" is not in the repo.'

    # A climb out of a read, whether from the call itself or from a name that holds its result.
    held = {match.group(1) for match in HELD_READ.finditer(masked)}
    for climb in CLIMB.finditer(masked):
        before = masked[: climb.start()].rstrip()
        direct = re.search(r"\bRepoFile\s*\.\s*\w+\s*\([^()]*\)$", before)
        name = re.search(r"(\w+)$", before)
        if direct or (name and name.group(1) in held):
            yield climb.start(), "a climb out of what RepoFile returns reads what nothing declares."
    if "RepoFile" in masked:
        for match in re.finditer(r'"\.\./', text):
            if masked[match.start()] == '"' and re.search(r"appending\w*\s*\(\s*(?:path:\s*)?$", masked[: match.start()]):
                yield match.start(), 'a path with ".." climbs out of what RepoFile returns.'

    for match in [*PATH_ARGUMENT.finditer(masked), *C_OPEN.finditer(masked)]:
        value = relative_literal(text, match.end())
        if value:
            yield match.start(), f'"{value}" is a relative path. Read a repo file through RepoFile.'

    names = {
        match.group(1): "holds a relative path"
        for match in HELD_LITERAL.finditer(masked)
        if relative_literal(text, match.end())
    }
    names.update({match.group(1): "holds the current directory" for match in HELD_CURRENT.finditer(masked)})
    for name, held_as in names.items():
        uses = r"\b(?:fileURLWithPath|filePath|atPath|contentsOfFile)\s*:\s*" + name + r"\b(?!\s*[.(])"
        for match in re.finditer(uses, masked):
            yield match.start(), f"{name} {held_as}, and a file API takes it. Read a repo file through RepoFile."

    for match in FROM_CURRENT.finditer(masked):
        yield match.start(), "a path built from the current directory can reach the repo. Use RepoFile."

    for match in FROM_ENVIRONMENT.finditer(text):
        if masked[match.start()] == text[match.start()]:
            yield match.start(), "a path to the repo comes from the environment. Use RepoFile."


def check(root):
    failed = 0
    for tree in TREES:
        for path in map(Path, swiftsrc.swift_files(root / tree)):
            relative = path.relative_to(root).as_posix()
            if relative in HELPERS:
                continue
            text = path.read_text(encoding="utf-8")
            for position, message in findings(root, relative, text):
                line = text.count("\n", 0, position) + 1
                print(f"error: {relative}:{line}: {message}", file=sys.stderr)
                failed += 1
    return failed


def self_test():
    allowed = {
        "an assertion's default argument": "func check(file: StaticString = #filePath) {}\n",
        "a default argument forwarded to assertions": "func check(\n  _ a: Int, file: StaticString = #filePath, line: "
        "UInt = #line\n) {\n  XCTFail(\"x\", file: file, line: line)\n}\n",
        "a saved and restored working directory": "let before = FileManager.default.currentDirectoryPath\n"
        "FileManager.default.changeCurrentDirectoryPath(before)\n",
        "another environment variable": 'let a = getenv("LANG")\n',
        "a relative name that no file API takes": 'let name = "a.txt"\nlet b = name.count\n',
        "a literal read": 'let a = RepoFile.file("docs/a.md")\nlet b = RepoFile.folder("docs")\n',
        "a generated read": 'let a = RepoFile.generated("build/out", from: ["docs/a.md"])\n',
        "raw and multiline strings": 'let a = #""quoted" (\\)"#\nlet b = #""""#\nlet c = """\n  #filePath\n  """\n',
        "a comment and a string": '// #filePath\nlet a = "#filePath and RepoFile"\n',
        "an absolute path, a product, and the helper's module": 'import RepoFiles\n'
        'let a = URL(fileURLWithPath: "/tmp/a")\nlet b = URL(fileURLWithPath: ".")\n',
    }
    refused = {
        "a path from the source file": "let a = URL(fileURLWithPath: #filePath)\n",
        "a path from #file": "let a = #file\n",
        "a variable path": "let a = RepoFile.file(name)\n",
        "an interpolated path": 'let a = RepoFile.file("docs/\\(name)")\n',
        "the helper passed around": "let a = names.map(RepoFile.file)\n",
        "a file that is not there": 'let a = RepoFile.file("docs/b.md")\n',
        "a folder that is a file": 'let a = RepoFile.folder("docs/a.md")\n',
        "a path out of the repo": 'let a = RepoFile.file("../docs/a.md")\n',
        "a generated read of a missing input": 'let a = RepoFile.generated("out", from: ["docs/b.md"])\n',
        "a relative path": 'let a = URL(fileURLWithPath: "Tests/a")\n',
        "the current directory": "let a = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)\n",
        "the environment": 'let a = ProcessInfo.processInfo.environment["SRCROOT"]\n',
        "a default argument that builds a path": "func p(here: StaticString = #filePath) -> URL "
        '{ URL(fileURLWithPath: "\\(here)") }\n',
        "a default argument named file that builds a path": "func p(file: StaticString = #filePath) -> URL "
        '{ URL(fileURLWithPath: "\\(file)") }\n',
        "a climb out of a read": 'let a = RepoFile.file("docs/a.md").deletingLastPathComponent()\n',
        "a climb out of a held read": 'let a = RepoFile.folder("docs")\nlet b = a.deletingLastPathComponent()\n',
        "a climb by two dots": 'let a = RepoFile.folder("docs").appendingPathComponent("../b")\n',
        "a held current directory": "let cwd = FileManager.default.currentDirectoryPath\n"
        "let u = URL(fileURLWithPath: cwd)\n",
        "a current directory joined to a path": 'let p = FileManager.default.currentDirectoryPath + "/docs"\n',
        "getenv": 'let a = getenv("SRCROOT")\n',
        "fopen": 'let f = fopen("docs/a.md", "r")\n',
        "a path held in a variable": 'let p = "docs/a.md"\nlet u = URL(fileURLWithPath: p)\n',
    }

    wrong = 0

    # Arguments: a name, whether the check of a whole tree fails, and the source under UITests, or None
    # for a tree without that folder.
    def whole(name, fails, source):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            (root / TREES[0]).mkdir(parents=True)
            if source is not None:
                (root / "UITests").mkdir()
                (root / "UITests/A.swift").write_text(source)
            try:
                with contextlib.redirect_stderr(io.StringIO()):
                    failed = check(root) > 0
            except OSError:
                failed = True
        if failed != fails:
            print(f"self-test: {name}: {'passed' if fails else 'failed'}", file=sys.stderr)
            return 1
        return 0

    wrong += whole("a tree with nothing to report", False, "let a = 1\n")
    wrong += whole("a violation in a tree", True, "let a = #file\n")
    wrong += whole("a tree that cannot be scanned", True, None)

    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch)
        (root / "docs").mkdir()
        (root / "docs/a.md").write_text("a\n")
        for name, source in allowed.items():
            if list(findings(root, "UITests/A.swift", source)):
                print(f"self-test: refused {name}: {list(findings(root, 'UITests/A.swift', source))}", file=sys.stderr)
                wrong += 1
        for name, source in refused.items():
            if not list(findings(root, "UITests/A.swift", source)):
                print(f"self-test: allowed {name}", file=sys.stderr)
                wrong += 1
    return wrong


def main():
    arguments = sys.argv[1:]
    if arguments[:1] == ["--self-test"]:
        sys.exit(1 if self_test() else 0)

    root = Path(arguments[0] if arguments else os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    try:
        failed = check(root)
    except OSError as problem:
        sys.exit(f"error: the scan of the tests failed: {problem}")
    if failed:
        sys.exit(1)
    print("Tests read repo files only through RepoFile.")


if __name__ == "__main__":
    main()
