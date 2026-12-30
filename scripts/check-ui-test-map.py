#!/usr/bin/env python3
"""Fails when scripts/ui-test-map.txt does not cover the app, or names what is not there.

scripts/ci-select.py chooses the UI classes of a source change from that map. Every app source target,
every file or folder directly under App/, every helper, and every UI test class needs an entry. A part
without one runs the whole UI suite, and a class without one is never chosen for a source change.

A wrong entry passes this check. Only a full run finds it.

Usage: check-ui-test-map.py [--self-test] [root]
"""

import importlib.util
import os
import sys
import tempfile

SCRIPTS = os.path.dirname(os.path.abspath(__file__))


def load_selection():
    spec = importlib.util.spec_from_file_location("ci_select", os.path.join(SCRIPTS, "ci-select.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def findings(select, root):
    layout = select.Layout(root)
    tests = select.UITests(root)
    ui_map = tests.map
    if ui_map.problem:
        yield ui_map.problem
        return

    sources = {
        name: folder for name, (_, _, folder) in layout.targets.items()
        if folder.startswith("Sources/") and name in layout.app_linked
    }
    paths = {}
    for folder in ("App", "Helpers"):
        directory = os.path.join(root, folder)
        for name in sorted(os.listdir(directory)) if os.path.isdir(directory) else ():
            if not name.startswith(".") and (folder == "App" or os.path.isdir(os.path.join(directory, name))):
                paths[f"{folder}/{name}"] = f"{folder}/{name}"

    keys = {key for key in ui_map.entries if not key.startswith("@")}
    for key in sorted(set(sources) | set(paths)):
        if key not in keys:
            yield f"{key} has no entry in {select.UI_MAP}"

    for key in sorted(keys):
        if "/" in key:
            if key not in paths:
                yield f"{key} has an entry, and is not a file or folder directly under App/ or a helper"
        elif key not in sources:
            yield f"{key} has an entry, and is not a source target the app links"

    listed = set().union(ui_map.entries["@smoke"], *(ui_map.entries[key] for key in keys))
    for name in tests.testable:
        if name not in listed:
            yield f"{name} has no entry in {select.UI_MAP}: list it under each part its tests drive"

    # An entry of "-" leaves the choice to the target graph, which may add nothing. A helper import that
    # cannot be read already runs the whole suite, so it says nothing about the entries.
    for key in sorted(keys & (set(sources) | set(paths))) if not layout.unread_import else ():
        example = f"{select.PACKAGE}/{sources[key]}/x.swift" if key in sources else key
        found, why = ui_map.classes(layout, example)
        if found is None and why != f"{key} has no entry in {select.UI_MAP}":
            yield f"{key}: a change to it runs the whole UI suite, since {why}"


def self_test(select):
    good_map = "@smoke: AUITests\nUsed: BUITests\nApp/Main.swift: AUITests\nHelpers/Tool: AUITests\n"
    good = {
        f"{select.PACKAGE}/Package.swift": (
            'let package = Package(\n  products: [.library(name: "Used", targets: ["Used"])],\n'
            '  targets: [\n    .target(name: "Used"),\n    .executableTarget(name: "Unlinked"),\n  ])\n'
        ),
        select.PROJECT: "productName = Used;\n",
        "App/Main.swift": "",
        "Helpers/Tool/main.swift": "import Used\n",
        select.UI_MAP: good_map,
    }
    for name in ("AUITests", "BUITests"):
        good[f"UITests/{name}.swift"] = f"import XCTest\n\nfinal class {name}: XCTestCase {{\n  func testA() {{}}\n}}\n"

    # Each case changes the good tree, and says what the check must report, or nothing.
    cases = [
        ("a map that covers the tree", {}, ""),
        ("a target with no entry", {select.UI_MAP: good_map.replace("Used: BUITests\n", "")}, "Used has no entry"),
        ("a file of App/ with no entry", {"App/Extra.swift": ""}, "App/Extra.swift has no entry"),
        ("a helper with no entry", {"Helpers/Other/main.swift": ""}, "Helpers/Other has no entry"),
        ("a UI class with no entry", {select.UI_MAP: good_map.replace("BUITests", "AUITests")},
         "BUITests has no entry"),
        ("an entry for a class the sources lack", {select.UI_MAP: good_map.replace("BUITests", "CUITests")},
         "names CUITests"),
        ("an entry for a target the app does not link", {select.UI_MAP: good_map + "Unlinked: AUITests\n"},
         "Unlinked has an entry"),
        ("an entry for a path that is gone", {select.UI_MAP: good_map + "App/Gone.swift: AUITests\n"},
         "App/Gone.swift has an entry"),
        ("an entry that names no class anywhere",
         {select.UI_MAP: good_map.replace("Used: BUITests", "Used: -").replace("Tool: AUITests", "Tool: BUITests")
          .replace("Helpers/Tool: BUITests", "Helpers/Tool: -").replace("@smoke: AUITests", "@smoke: AUITests BUITests"),
          "Helpers/Tool/main.swift": ""},
         "Used: a change to it runs the whole UI suite"),
        ("a group the map lacks", {select.UI_MAP: good_map + "App/Gone.swift: @gone\n"}, "the map lacks"),
        ("two entries for one key", {select.UI_MAP: good_map + "Used: AUITests\n"}, "two entries"),
        ("no smoke set", {select.UI_MAP: good_map.replace("@smoke: AUITests\n", "")}, "no @smoke"),
    ]

    failed = False
    for name, changes, wanted in cases:
        with tempfile.TemporaryDirectory() as root:
            for path, text in {**good, **changes}.items():
                target = os.path.join(root, path)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                with open(target, "w", encoding="utf-8") as handle:
                    handle.write(text)

            found = list(findings(select, root))
            if (wanted and not any(wanted in line for line in found)) or (not wanted and found):
                print(f"self-test: {name}: wanted {wanted or 'nothing'}, and found {found}", file=sys.stderr)
                failed = True
    return failed


def main():
    arguments = sys.argv[1:]
    select = load_selection()
    if arguments[:1] == ["--self-test"]:
        sys.exit(1 if self_test(select) else 0)

    found = list(findings(select, arguments[0] if arguments else os.path.dirname(SCRIPTS)))
    for line in found:
        print(f"error: {line}", file=sys.stderr)
    if found:
        sys.exit(1)
    print("The UI test map covers every app source, helper, and UI class.")


if __name__ == "__main__":
    main()
