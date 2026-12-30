#!/usr/bin/env python3
"""Fails when a test target can launch a built executable that it does not depend on.

A package test launches a helper or a fixture program from the folder SwiftPM builds into. The test
selection sees that only through the test target's dependencies in Package.swift. Without one, a change
to the program runs none of the tests that launch it.

A test target that names an executable target in a string must depend on it. A support target may
instead offer a launcher, listed in LAUNCHERS, and then every target whose code names the launcher must
depend on the program. A name built at run time is not seen.

Usage: check-helper-launches.py [--self-test] [root]
"""

import importlib.util
import os
import re
import sys

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPTS)

import swiftsrc  # noqa: E402

PACKAGE = "Packages/UnitermKit"

# Each launcher a support target offers: the name its callers write, the file that holds it, and the
# program it launches.
LAUNCHERS = {
    "DocumentFixtures.packageHelper": ("Tests/DocumentTestSupport/DocumentFixtures.swift", "DocumentDecoderHelper"),
    "ImageFixtures.packageHelper": ("Tests/ImageTestSupport/ImageFixtures.swift", "ImageDecoderHelper"),
    "liveLookupPool": ("Tests/LookupTestSupport/FakeLookups.swift", "LookupHelper"),
}


def findings(targets, reach, files, launchers):
    """`targets` is name to (kind, dependencies, folder), and `files` is package path to (target, text)."""
    programs = {name for name, (kind, _, _) in targets.items() if kind == "executableTarget"}
    listed = {(path, program) for path, program in launchers.values()}
    named = re.compile('"(' + "|".join(map(re.escape, sorted(programs))) + ')"') if programs else None
    masked = {path: swiftsrc.mask(text) for path, (_, text) in files.items()}

    for path, (target, text) in sorted(files.items()):
        # A line comment may name a program it does not launch.
        code = "\n".join(line for line in text.split("\n") if not line.lstrip().startswith("//"))
        for program in sorted(set(named.findall(code)) if named else ()):
            if program in reach[target] or (path, program) in listed:
                continue
            if targets[target][0] == "testTarget":
                yield f"{path}: {target} names {program} and does not depend on it. Add the dependency."
            else:
                yield (f"{path}: {target} names {program} and does not depend on it. List its launcher in "
                       "LAUNCHERS, so its callers are held to the dependency.")

    for call, (home, program) in sorted(launchers.items()):
        member = call.rsplit(".", 1)[-1]
        if home not in files or f'"{program}"' not in files[home][1] or not re.search(rf"\bfunc\s+{member}\b", masked[home]):
            yield f"{home}: no longer holds the launcher {call} of {program}. Update LAUNCHERS."
            continue

        # Another function beside it could call it under a name no caller is held to.
        if len(re.findall(rf"\b{member}\b", masked[home])) != 1:
            yield f"{home}: names {member} more than once, so a wrapper could hide {call}. List the wrapper."

        pattern = re.compile(r"\b" + r"\s*\.\s*".join(map(re.escape, call.split("."))) + r"\b")
        for path, (target, _) in sorted(files.items()):
            if path != home and program not in reach[target] and pattern.search(masked[path]):
                yield f"{path}: {target} uses {call} and does not depend on {program}. Add the dependency."


def self_test():
    targets = {
        "Helper": ("executableTarget", [], "Sources/Helper"),
        "Support": ("target", [], "Tests/Support"),
        "Depends": ("testTarget", ["Helper", "Support"], "Tests/Depends"),
        "Lacks": ("testTarget", ["Support"], "Tests/Lacks"),
    }
    reach = {name: {name, *names} for name, (_, names, _) in targets.items()}
    launcher = 'enum Fixtures {\n  static func helper() -> String { "Helper" }\n}\n'
    table = {"Fixtures.helper": ("Tests/Support/Fixtures.swift", "Helper")}
    home = {"Tests/Support/Fixtures.swift": ("Support", launcher)}
    literal = 'let path = "Helper"\n'
    call = "let path = Fixtures\n  .helper()\n"

    cases = [
        ("a test names a program it depends on", {**home, "Tests/Depends/A.swift": ("Depends", literal)}, table, False),
        ("a test names a program it lacks", {**home, "Tests/Lacks/A.swift": ("Lacks", literal)}, table, True),
        ("a comment names a program", {**home, "Tests/Lacks/A.swift": ("Lacks", '// "Helper"\n')}, table, False),
        ("a call of a launcher with the dependency", {**home, "Tests/Depends/A.swift": ("Depends", call)}, table, False),
        ("a call of a launcher without it", {**home, "Tests/Lacks/A.swift": ("Lacks", call)}, table, True),
        ("a support target's unlisted launcher", home, {}, True),
        ("a support file that calls a launcher without it",
         {**home, "Tests/Support/Other.swift": ("Support", call)}, table, True),
        ("a wrapper beside the launcher",
         {"Tests/Support/Fixtures.swift": ("Support", launcher + "func wrapped() { _ = Fixtures.helper() }\n")},
         table, True),
        ("a listed launcher that is gone", {}, table, True),
    ]

    failed = False
    for name, files, launchers, refused in cases:
        found = list(findings(targets, reach, files, launchers))
        if bool(found) != refused:
            print(f"self-test: {name}: {'allowed' if refused else found}", file=sys.stderr)
            failed = True
    return failed


def main():
    arguments = sys.argv[1:]
    if arguments[:1] == ["--self-test"]:
        sys.exit(1 if self_test() else 0)

    root = arguments[0] if arguments else os.path.dirname(SCRIPTS)
    spec = importlib.util.spec_from_file_location("ci_first_try_report", os.path.join(SCRIPTS, "ci-first-try-report.py"))
    manifest = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(manifest)
    manifest.PACKAGE = os.path.join(root, PACKAGE)
    targets = manifest.package_targets()
    reach = {name: manifest.reach_of(targets, name) for name in targets}

    files = {}
    for target, (_, _, folder) in targets.items():
        if not folder.startswith("Tests/"):
            continue
        for directory, _, names in os.walk(os.path.join(root, PACKAGE, folder)):
            for name in names:
                if name.endswith(".swift"):
                    path = os.path.join(directory, name)
                    with open(path, encoding="utf-8", errors="replace") as handle:
                        files[os.path.relpath(path, os.path.join(root, PACKAGE))] = (target, handle.read())

    found = list(findings(targets, reach, files, LAUNCHERS))
    for line in found:
        print(f"error: {line}", file=sys.stderr)
    if found:
        sys.exit(1)
    print("Every test target depends on each built program it can launch.")


if __name__ == "__main__":
    main()
