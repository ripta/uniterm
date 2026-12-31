#!/usr/bin/env python3
"""Chooses the tests, the macOS checks, and the CI jobs that a set of changed files needs.

CI and `make test-changed` both call it, so the same changed files select the same tests.

    ci-select.py ci                      plan a CI run from GitHub's environment variables
    ci-select.py local [options]         plan the changes in this checkout, and run them
    ci-select.py replay [options]        measure what package selection skips over merged pull requests
    ci-select.py graph --check DUMP      compare the target graph with `swift package dump-package`

Package tests are chosen by the target graph in Package.swift, plus the repo files each test declares
through RepoFile. UI tests are chosen by the names a changed UITests file declares, followed through
the helpers and the base class to the classes that use them, plus the classes that declare a changed
file. For a change to the app's source, scripts/ui-test-map.txt lists the UI classes of each target,
file of App/, and helper. The target graph adds those of the helpers built from a changed module, and
of the applets it serves, or the smoke set for a module nearly every applet uses. A source file the
map cannot place runs the whole UI suite. A source file in no target that no package test declares,
and a path nothing here recognizes, run every package test.

Every part errs toward running more. See "How CI and local runs choose tests" in README.md.
"""

import argparse
import collections
import importlib.util
import json
import math
import os
import re
import subprocess
import sys
import tempfile

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPTS)

import swiftsrc  # noqa: E402

PACKAGE = "Packages/UnitermKit"
PROJECT = "uniterm.xcodeproj/project.pbxproj"
UI_TESTS = "UITests/"
UI_MAP = "scripts/ui-test-map.txt"
FULL_LABEL = "ci/full"

# A change to one of these runs everything. They decide what is built, or run the tests, or choose them.
EVERYTHING = {
    f"{PACKAGE}/Package.swift": "the package manifest",
    f"{PACKAGE}/Package.resolved": "the package pins",
    "uniterm.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved": "the package pins",
    "ghostty.pin": "the Ghostty and Xcode pin",
}
for _name in ("build-ghostty.sh",):
    EVERYTHING[f"scripts/{_name}"] = "the Ghostty build"
for _name in (
    "run-swift-tests.sh", "run-ui-tests.sh", "run-ui-test-selection.sh", "shard-ui-tests.sh",
    "list-ui-test-classes.sh", "ui-test-runner.sh", "run-ui-tests-in-vm.sh", "ui-test-vm-guest.sh",
    "ui-test-vm-pool.sh", "ui-test-vm-provision.sh", "ui-test-vm-clean-builds.sh", "ui-test-setup.sh",
    "run-in-desktop-session.sh", "ui-run-record.py", "ui-run-reaches.py", "report-crash-reports.py",
    "collect-ui-test-log.sh", "drop-ghosttykit-modules.sh", "getmac-unlock-desktop.sh",
    "getmac-lock-flags.c",
):
    EVERYTHING[f"scripts/{_name}"] = "a script that runs the tests"
for _name in ("ci-select.py", "swiftsrc.py", "ci-first-try-report.py", "ui-test-class-times.txt",
              "ci-job-times.txt", "package-test-times.txt", "ui-test-map.txt"):
    EVERYTHING[f"scripts/{_name}"] = "the selection itself"

# Scripts that no test runs. The always-run Linux job covers them, and the macOS checks have inputs of
# their own.
NO_TEST_SCRIPTS = re.compile(
    r"scripts/(?:check-[\w-]+\.(?:sh|py)|ci-mac-choice\.sh|ci-rerun-unstarted\.sh|ci-result\.sh|"
    r"ci-nightly\.py|ci-waiting-evidence\.sh|flaky-clean-runs\.py|ui-test-class-times\.py|test-ci\.sh|"
    r"package-test-times\.py|"
    r"ghostty-proof-key\.sh|ghostty-offline-check\.sh|swiftpm-offline-check\.sh|vendor-janet\.sh|"
    r"collect-licenses\.sh|fetch-starter-list\.sh|fetch-web-assets\.sh|adapter-digest\.sh|"
    r"private-webkit-signatures\.sh|make-host-look-alikes\.py|self-test-lib\.sh)"
)

# What the app and its helpers are built from. The map places a change to one, or it runs the whole UI
# suite.
SOURCE_FOLDERS = (f"{PACKAGE}/Sources/", "App/", "Helpers/", "UITestFixtures/", "Support/", "Licenses/")

# The files known to reach no test. A declared read of one still runs its test.
NO_TEST_FILES = {"tart.pin", ".rumdl.toml", ".gitignore", ".swift-format"}

MAKE_GOALS = {
    "package": [
        ["ci-package-job", "SHARD=0", "TESTS=shard"],
        ["test-package-shard", "SHARD=0"],
        ["test-package-shard", "SHARD=1"],
        # A target with log store classes, so the dry run also shows how the recipe finds and runs them.
        ["test-package-planned", "PACKAGE_TARGETS=BrowserModelTests"],
    ],
    "app": [["test-app-shard", "SHARD=0", "SHARDS=1"], ["test-app-shard-here", "SHARD=0", "SHARDS=1"]],
}

# The macOS checks, in the order a job runs them. The first group needs no build of the tests.
CHECKS_BEFORE = ("fmt-check", "test-ci", "check-private-webkit", "check-path-names")
CHECKS_AFTER = ("test-helper-sandbox", "swiftpm-offline-check")
CHECKS = CHECKS_BEFORE + CHECKS_AFTER

# The files the offline Ghostty proof key names. make test-ci holds it to scripts/ghostty-proof-key.sh.
PROOF_INPUTS = {
    "ghostty.pin", "scripts/build-ghostty.sh", "scripts/ghostty-offline-check.sh",
    "scripts/ghostty-proof-key.sh", ".github/workflows/ci.yml", ".github/actions/macos-setup/action.yml",
}

# Lines of the Makefile that a dry run does not show, though they change what a recipe does.
UNSHOWN = re.compile(
    r"^\s*(?:override\s+)?(?:SHELL|\.SHELLFLAGS|MAKEFLAGS|\.ONESHELL|\.EXPORT_ALL_VARIABLES|export|unexport|"
    r"-?include|vpath|VPATH)\b|:\s*(?:private\s+|override\s+)*export\b"
    r"|^\s*\.(?:IGNORE|SILENT|POSIX|DELETE_ON_ERROR)\b"
)

# A test target that no run takes, and the target whose run builds it, since any run of the package
# builds every test target into the one bundle.
BUILT_BY = {"BrowserInspectorSmokeTests": "BrowserInspectorTests"}
# Code in a C or Objective-C target that runs as the bundle loads, so it runs under every test target
# and not only the ones that name it.
AT_LOAD = re.compile(r"__attribute__\s*\(\(\s*constructor|^\s*\+\s*\(\s*void\s*\)\s*load\b", re.MULTILINE)

# An import of a module, in any of Swift's forms, and any line that begins one.
IMPORT = re.compile(
    r"^[ \t]*(?:@\w+(?:\([^)\n]*\))?[ \t]+)*(?:(?:public|package|internal|fileprivate|private)[ \t]+)?"
    r"import[ \t]+(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?([^\W\d]\w*)",
    re.MULTILINE,
)
IMPORT_LINE = re.compile(r"^[ \t]*(?:@\w+(?:\([^)\n]*\))?[ \t]+|[a-z]+[ \t]+)*import\b", re.MULTILINE)


def load_first_try():
    spec = importlib.util.spec_from_file_location("ci_first_try_report", os.path.join(SCRIPTS, "ci-first-try-report.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def git(root, *arguments):
    return subprocess.run(["git", "-C", root, *arguments], capture_output=True)


def read_head(root, path):
    try:
        with open(os.path.join(root, path), encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except (FileNotFoundError, IsADirectoryError, NotADirectoryError):
        return None


def read_base(root, base, path):
    out = git(root, "show", f"{base}:{path}")
    return out.stdout.decode("utf-8", errors="replace") if out.returncode == 0 else None


def files_under(root, folder, suffix=""):
    found = []
    for directory, _, names in os.walk(os.path.join(root, folder)):
        for name in names:
            if name.endswith(suffix):
                found.append(os.path.relpath(os.path.join(directory, name), root).replace(os.sep, "/"))
    return sorted(found)


class Selection:
    """What a change needs, and the rule that chose each part."""

    def __init__(self):
        self.package_all = False
        self.ui_all = False
        self.package = {}
        self.ui = {}
        self.package_why = ""
        self.ui_why = ""
        self.checks = {}

    def all_package(self, why):
        if not self.package_all:
            self.package_all, self.package_why = True, why

    def all_ui(self, why):
        if not self.ui_all:
            self.ui_all, self.ui_why = True, why

    def everything(self, why):
        self.all_package(why)
        self.all_ui(why)

    def check(self, name, why):
        self.checks.setdefault(name, why)

    def all_checks(self, why):
        for name in CHECKS:
            self.check(name, why)


class Layout:
    """The package's targets, as the manifest in the checkout declares them."""

    def __init__(self, root):
        first_try = load_first_try()
        first_try.PACKAGE = os.path.join(root, PACKAGE)
        self.targets = first_try.package_targets()
        self.reach = {name: first_try.reach_of(self.targets, name) for name in self.targets}
        self.tests = sorted(
            name for name, (kind, _, _) in self.targets.items()
            if kind == "testTarget" and name != "BrowserInspectorSmokeTests"
        )

        manifest = read_head(root, f"{PACKAGE}/Package.swift") or ""
        self.products = {
            match.group(1): re.findall(r'"([^"]+)"', match.group(2))
            for match in re.finditer(r'\.library\(\s*name:\s*"([^"]+)",\s*targets:\s*\[([^\]]*)\]', manifest)
        }

        # A product the project links pulls its targets, and all they depend on, into the app or a helper.
        linked = re.findall(r"productName = ([\w-]+);", read_head(root, PROJECT) or "")
        self.app_linked = set()
        for product in linked:
            for name in self.products.get(product, []):
                self.app_linked |= self.reach.get(name, set())

        # Each helper's import closure, by the helper's folder.
        self.helpers, self.unread_import = collections.defaultdict(set), ""
        for path in files_under(root, "Helpers", ".swift"):
            try:
                text = swiftsrc.mask(read_head(root, path))
            except swiftsrc.Unreadable:
                self.unread_import = path
                continue
            read = {match.start(): match.group(1) for match in IMPORT.finditer(text)}
            if any(line.start() not in read for line in IMPORT_LINE.finditer(text)):
                self.unread_import = path
            for name in read.values():
                self.helpers["/".join(path.split("/")[:2])] |= self.reach.get(name, set())
        self.helper_closure = set().union(*self.helpers.values()) if self.helpers else set()
        self.root = root

    def owner(self, path):
        """The target whose folder holds a path of the package, or None."""
        inside = path[len(PACKAGE) + 1 :]
        owners = [name for name, (_, _, folder) in self.targets.items() if inside.startswith(folder + "/")]
        return max(owners, key=lambda name: len(self.targets[name][2])) if owners else None

    def runs_at_load(self, target):
        folder = self.targets[target][2]
        return any(
            AT_LOAD.search(read_head(self.root, path) or "")
            for path in files_under(self.root, f"{PACKAGE}/{folder}", (".c", ".m", ".mm", ".cpp"))
        )

    def dependents(self, target):
        return [name for name in self.tests if target in self.reach[name]]


class MapError(Exception):
    pass


def parse_map(text):
    """The entries of a UI test map, each a key and the set of classes it lists, with groups expanded."""
    lines = []
    for number, line in enumerate(text.split("\n"), 1):
        line = line.split("#", 1)[0].rstrip()
        if not line.strip():
            continue
        if line[0] in " \t":
            if not lines:
                raise MapError(f"line {number} continues no entry")
            lines[-1][1] += " " + line.strip()
        else:
            lines.append([number, line])

    written = {}
    for number, line in lines:
        key, separator, classes = line.partition(":")
        key = key.strip()
        if not separator or not key or len(key.split()) != 1 or not classes.split():
            raise MapError(f"line {number} is not \"key: classes\"")
        if key in written:
            raise MapError(f"{key} has two entries")
        written[key] = classes.split()

    def expand(key, seen):
        if key in seen:
            raise MapError(f"{key} holds itself")
        found = set()
        for token in written[key]:
            if token.startswith("@"):
                if token not in written:
                    raise MapError(f"{key} names the group {token}, which the map lacks")
                found |= expand(token, seen | {key})
            elif token != "-":
                found.add(token)
        return found

    entries = {key: expand(key, frozenset()) for key in written}
    if not entries.get("@smoke"):
        raise MapError("the map lists no @smoke classes")
    return entries


def applets_of(layout):
    return sorted(name for name in layout.targets if name.endswith("Applet"))


class UIMap:
    """The UI classes of each part of the app. `problem` says why the map cannot be trusted."""

    def __init__(self, root, testable):
        self.entries, self.problem = {}, ""
        try:
            text = read_head(root, UI_MAP)
            if text is None:
                raise MapError("there is no map")
            self.entries = parse_map(text)
        except MapError as problem:
            self.problem = f"{UI_MAP} cannot be read: {problem}"
            return

        unknown = sorted(set().union(*self.entries.values()) - set(testable))
        if unknown:
            self.problem = f"{UI_MAP} names {unknown[0]}, which the UI tests lack"

    def classes(self, layout, path):
        """The UI classes a change to a source path runs, each with the reason, or None and why not.

        None means the map cannot place the path, so the whole suite runs.
        """
        if self.problem:
            return None, self.problem

        found = {}

        def add(key, why):
            if key not in self.entries:
                return False
            for name in self.entries[key]:
                found.setdefault(name, why)
            return True

        missing = f"{path} has no entry in {UI_MAP}"
        if path.startswith(("App/", "Helpers/")):
            key = "/".join(path.split("/")[:2])
            if not add(key, f"{path} changed, and the map lists it for {key}"):
                return None, missing
        elif path.startswith(f"{PACKAGE}/Sources/"):
            # A helper's import the plan cannot read may be the one that builds the helper from this module.
            if layout.unread_import:
                return None, f"{layout.unread_import} has an import the plan cannot read"

            target = layout.owner(path)
            if target is None:
                return None, f"{path} is in no target"

            helpers = sorted(name for name, closure in layout.helpers.items() if target in closure)
            if target in layout.app_linked:
                if not add(target, f"{path} is in {target}"):
                    return None, missing

                # Nearly every applet means all of them, or all but one.
                applets = applets_of(layout)
                served = [applet for applet in applets if target in layout.reach[applet]]
                if served and len(served) >= len(applets) - 1:
                    add("@smoke", f"{path} is in {target}, which {len(served)} of {len(applets)} applets use")
                else:
                    for applet in served:
                        if not add(applet, f"{path} is in {target}, which {applet} uses"):
                            return None, f"{applet} has no entry in {UI_MAP}"
            elif not helpers:
                return None, f"{path} is in {target}, which neither the app nor a helper is built from"

            for helper in helpers:
                if not add(helper, f"{path} is in {target}, which {helper} is built from"):
                    return None, f"{helper} has no entry in {UI_MAP}"
        else:
            return None, f"{path} is app source that the map does not cover"

        return (found, "") if found else (None, f"the map lists no UI class for {path}")


def covers(kind, paths, changed):
    if kind == "file":
        return changed == paths[0]
    if kind == "folder":
        return changed.startswith(paths[0].rstrip("/") + "/")
    return any(changed == source or changed.startswith(source.rstrip("/") + "/") for source in paths[1:])


def package_reads(root):
    """Each declared read under the package's tests, as (file, kind, paths)."""
    reads = []
    for path in files_under(root, f"{PACKAGE}/Tests", ".swift"):
        if path.startswith(f"{PACKAGE}/Tests/RepoFiles/"):
            continue
        text = read_head(root, path)
        if "RepoFile" not in text:
            continue
        masked = swiftsrc.mask(text)
        reads += [(path, kind, paths) for _, kind, paths in swiftsrc.declared_reads(text, masked) if kind]
    return reads


class Unit:
    """One declaration of a UITests file: a type's header or member, or a top-level declaration."""

    def __init__(self, path, keyword, names, private, uses, owner=None, kind=None, owner_private=False, header=False):
        self.path = path
        self.keyword = keyword
        self.names = names
        self.private = private
        self.uses = uses
        self.owner = owner
        self.kind = kind
        self.owner_private = owner_private
        self.header = header
        self.reads = []


class UIFile:
    def __init__(self, path, text):
        masked = swiftsrc.mask(text)
        self.units = []
        # Each class this file declares, with its superclass clause.
        self.classes = {}
        # Each type this file declares test methods in, by a class body or an extension.
        self.tested = set()
        spans = []

        def uses(start, stop):
            return set(swiftsrc.IDENTIFIER.findall(masked[start:stop]))

        declared = swiftsrc.declarations(masked)
        if not declared:
            raise swiftsrc.Unreadable("no declaration")
        self.unattributed = swiftsrc.unattributed(masked, declared)

        for declaration in declared:
            if declaration.members is None:
                unit = Unit(path, declaration.keyword, declaration.names, declaration.private,
                            uses(declaration.start, declaration.stop))
                self.units.append(unit)
                spans.append((declaration.start, declaration.stop, unit))
                continue

            owner = declaration.names[0] if declaration.names else None
            opening = masked.find("{", declaration.start)
            header = Unit(path, declaration.keyword, [], declaration.private, uses(declaration.start, opening),
                          owner, declaration.keyword, declaration.private, header=True)
            header.inherits = declaration.inherits
            self.units.append(header)
            spans.append((declaration.start, opening, header))

            if declaration.keyword == "class" and owner:
                self.classes[owner] = declaration.inherits[0] if declaration.inherits else None

            for member in declaration.members:
                unit = Unit(path, member.keyword, member.names, member.private or declaration.private,
                            uses(member.start, member.stop), owner, declaration.keyword, declaration.private)
                self.units.append(unit)
                spans.append((member.start, member.stop, unit))
                if member.keyword == "func" and member.names and member.names[0].startswith("test"):
                    self.tested.add(owner)

        for position, kind, paths in swiftsrc.declared_reads(text, masked):
            if not kind:
                continue
            holders = [unit for start, stop, unit in spans if start <= position < stop]
            for unit in holders[-1:] or self.units:
                unit.reads.append((kind, paths))


class UIModel:
    def __init__(self, files):
        self.files = files
        self.superclass = {}
        for file in files.values():
            self.superclass.update(file.classes)

        self.test_classes = {name for name in self.superclass if self.is_test(name)}
        self.bases = {parent for parent in self.superclass.values() if parent in self.superclass}
        tested = set().union(*(file.tested for file in files.values())) if files else set()
        self.testable = sorted(name for name in self.test_classes if any(c in tested for c in self.chain(name)))

    def chain(self, name):
        seen = []
        while name and name not in seen:
            seen.append(name)
            name = self.superclass.get(name)
        return seen

    def is_test(self, name):
        return "XCTestCase" in self.chain(name)

    def exports(self, file):
        """The names a file declares that another file can use."""
        names = set()
        for unit in file.units:
            if unit.header:
                declares = unit.kind != "extension" or unit.inherits
                if declares and unit.owner and not unit.private:
                    names.add(unit.owner)
                continue
            if unit.private:
                continue
            if unit.owner is None:
                names.update(unit.names)
                continue

            # An extension of a test class, unlike the class's own body, is often a helper in another
            # file, so its names count.
            leaf_test = (
                unit.kind == "class" and unit.owner in self.test_classes and unit.owner not in self.bases
            )
            if leaf_test:
                continue
            # A member of a type the tests declare is reached through the type's name. A member of
            # an extension, or of the shared base class, is called by its own.
            if unit.kind == "extension" or unit.owner in self.test_classes:
                names.update(unit.names)
                if not unit.names or unit.keyword in ("init", "subscript", "deinit"):
                    names.add(unit.owner)
            elif not unit.owner_private:
                names.add(unit.owner)
        return names

    def select(self, seeds, units):
        """The test classes that the seeded names and units reach, each with the reason.

        `seeds` are (name, why) pairs that every file can use. `units` are (unit, why) pairs that
        changed in themselves, such as one that reads a changed file.
        """
        users = collections.defaultdict(list)
        for file in self.files.values():
            for unit in file.units:
                for name in unit.uses:
                    users[name].append(unit)

        tainted, work, selected = set(), [], {}

        def taint(name, scope, why):
            if name and (name, scope) not in tainted:
                tainted.add((name, scope))
                work.append((name, scope, why))

        def hit(unit, why):
            scope = unit.path if unit.private else None
            owner = unit.owner
            if owner in self.test_classes:
                if owner not in self.bases:
                    selected.setdefault(owner, why)
                    taint(owner, None, why)
                    if unit.kind == "extension":
                        for name in unit.names:
                            taint(name, scope, why)
                    return
                test = unit.keyword == "func" and unit.names and unit.names[0].startswith("test")
                if unit.kind == "class" or test:
                    taint(owner, None, why)
                    return
                if unit.header:
                    return
                for name in unit.names:
                    taint(name, scope, why)
                if not unit.names:
                    taint(owner, None, why)
                return

            if unit.header:
                if unit.kind != "extension":
                    taint(owner, scope, why)
                return
            if owner is None:
                for name in unit.names:
                    taint(name, scope, why)
                return
            if unit.kind == "extension":
                for name in unit.names:
                    taint(name, scope, why)
                if not unit.names or unit.keyword in ("init", "subscript", "deinit"):
                    taint(owner, None, why)
            else:
                taint(owner, unit.path if unit.owner_private else None, why)

        for name, why in seeds:
            taint(name, None, why)
        for unit, why in units:
            hit(unit, why)

        while work:
            name, scope, why = work.pop()
            for unit in users.get(name, ()):
                if scope is None or unit.path == scope:
                    hit(unit, why)

        return {name: why for name, why in selected.items() if name in self.testable}


class UITests:
    """The UI test sources of a checkout, parsed once, and the map that places its app sources."""

    def __init__(self, root):
        self.files, self.problem = {}, ""
        try:
            for path in files_under(root, "UITests", ".swift"):
                self.files[path] = UIFile(path, read_head(root, path))
        except swiftsrc.Unreadable as problem:
            self.problem = f"a UITests file cannot be read: {problem}"

        self.testable = [] if self.problem else UIModel(self.files).testable
        self.map = UIMap(root, self.testable)
        if self.problem:
            self.map.problem = self.problem


def select_ui(root, base, changed, tests, selection):
    """Adds the UI classes that changed UITests files, and changed files that UI tests read, reach."""
    if tests.problem:
        # With no model, nothing says which classes a changed file reaches, a UITests file or not.
        selection.all_ui(tests.problem)
        return

    files = tests.files

    reading = [
        (unit, f"reads {path}")
        for path in changed
        for file in files.values()
        for unit in file.units
        if any(covers(kind, paths, path) for kind, paths in unit.reads)
    ]

    model = UIModel(files)
    seeds, direct = [], {}

    for path in changed:
        if not path.startswith(UI_TESTS):
            continue
        if not path.endswith(".swift"):
            selection.all_ui(f"{path} is not a Swift file of the UI tests")
            continue

        versions = [files[path]] if path in files else []
        before = read_base(root, base, path)
        if before is not None:
            try:
                versions.append(UIFile(path, before))
            except swiftsrc.Unreadable as problem:
                selection.all_ui(f"{path} cannot be read as it was: {problem}")

        for version in versions:
            if version.unattributed:
                selection.all_ui(f"{path} declares {version.unattributed[0]}")
            # A removed name still selects what used it, so both versions count.
            seeds += [(name, f"uses {name}, which {path} declares") for name in model.exports(version)]
            for name in set(version.classes) | version.tested:
                direct[name] = f"{path} changed"

    found = model.select(seeds, reading)
    for name, why in direct.items():
        if name in model.testable:
            found[name] = why

    for name, why in found.items():
        selection.ui.setdefault(name, why)
    if model.testable and set(selection.ui) >= set(model.testable):
        first = next((why for name, why in sorted(selection.ui.items())), "every class is reached")
        selection.all_ui(f"every class is reached, such as: {first}")


def without_comments(text):
    return [line.rstrip() for line in (text or "").split("\n") if line.strip() and not line.strip().startswith("#")]


def workflow_blocks(text):
    """A workflow's top-level keys and jobs, each with its lines, comments left out."""
    blocks, key, in_jobs = collections.defaultdict(list), "header", False
    for line in without_comments(text):
        top = re.match(r"^([\w-]+):", line)
        job = re.match(r"^  ([\w-]+):", line)
        if top:
            key, in_jobs = top.group(1), top.group(1) == "jobs"
        elif in_jobs and job:
            key = f"jobs.{job.group(1)}"
        blocks[key].append(line)
    return blocks


def compare_github(root, base, changed, selection):
    workflow = ".github/workflows/ci.yml"
    before, after = workflow_blocks(read_base(root, base, workflow)), workflow_blocks(read_head(root, workflow))

    def users(action):
        return {
            key
            for blocks in (before, after)
            for key, lines in blocks.items()
            if key.startswith("jobs.") and any(f"./.github/actions/{action}" in line for line in lines)
        }

    def differs_in(key, why):
        if key in ("env", "defaults", "jobs.swiftpm"):
            selection.everything(why)
            selection.all_checks(why)
        elif key == "jobs.package":
            selection.all_package(why)
            selection.all_checks(why)
        elif key == "jobs.app":
            selection.all_ui(why)
            selection.all_checks(why)
        elif key == "jobs.changes":
            selection.everything(why)
            selection.all_checks(why)
        elif key not in (
            "header", "name", "on", "permissions", "concurrency", "jobs", "jobs.mac-caches", "jobs.checks",
            "jobs.ghostty-offline", "jobs.ci",
        ):
            selection.everything(why)
            selection.all_checks(why)

    for path in changed:
        if not path.startswith(".github/"):
            continue
        if path == workflow:
            for key in sorted(set(before) | set(after)):
                if before.get(key) == after.get(key):
                    continue
                differs_in(key, f"{path}: {key} differs")
                if key == "jobs.app":
                    lines = set(before.get(key, [])) ^ set(after.get(key, []))
                    if any("package" in line.lower() for line in lines):
                        selection.all_package(f"{path}: the app job's package test lines differ")
        elif path in (".github/workflows/nightly.yml", ".github/workflows/rerun-unstarted.yml"):
            continue
        elif path.startswith(".github/actions/"):
            if without_comments(read_base(root, base, path)) == without_comments(read_head(root, path)):
                continue
            for key in users(path.split("/")[2]):
                differs_in(key, f"{path} changed, which {key} uses")
        else:
            selection.everything(f"the selection does not recognize {path}")
            selection.all_checks(f"the selection does not recognize {path}")


def with_prefixes_shown(makefile):
    """A Makefile whose dry run shows each recipe line's prefixes, which make otherwise strips.

    A `-` lets a failed line pass, so adding one must count as a difference. A `+` line would also run
    under -n, which this keeps it from.
    """
    lines, continued = [], False
    for line in makefile.split("\n"):
        prefixed = None if continued else re.match(r"\t[ \t]*([-+@][-+@ \t]*)", line)
        if prefixed:
            marks = "".join(sorted(set(prefixed.group(1)) - {" ", "\t"}))
            line = f"\t__prefix_{marks}__ " + line[prefixed.end() :]
        continued = line.endswith("\\")
        lines.append(line)
    return "\n".join(lines)


def expansion(root, makefile, goal):
    """What `make -n` prints for a goal under a Makefile's text, or None when it fails."""
    if makefile is None:
        return None
    environment = {
        name: value for name, value in os.environ.items()
        if name not in ("MAKEFLAGS", "MFLAGS", "MAKELEVEL", "MAKEOVERRIDES")
    }
    with tempfile.NamedTemporaryFile("w", suffix=".mk") as handle:
        handle.write(with_prefixes_shown(makefile))
        handle.flush()
        out = subprocess.run(
            # The Makefile refuses an old bash, which a dry run never runs.
            ["make", "-n", "--no-print-directory", "-C", root, "-f", handle.name, *goal, "BASH_MAJOR=5"],
            capture_output=True, text=True, env=environment,
        )
    return out.stdout.replace(handle.name, "Makefile") if out.returncode == 0 else None


def compare_makefile(root, base, selection):
    before, after = read_base(root, base, "Makefile"), read_head(root, "Makefile")

    def differs(goal):
        old, new = expansion(root, before, goal), expansion(root, after, goal)
        return old is None or new is None or old != new

    def unshown(text):
        return [line for line in (text or "").split("\n") if UNSHOWN.search(line)]

    if unshown(before) != unshown(after):
        why = "Makefile: a line a dry run does not show differs, such as SHELL or an export"
        selection.everything(why)
        selection.all_checks(why)
        return

    if any(differs(goal) for goal in MAKE_GOALS["package"]):
        selection.all_package("Makefile: what the package job runs differs")
    if any(differs(goal) for goal in MAKE_GOALS["app"]):
        selection.all_ui("Makefile: what the UI job runs differs")
    for name in CHECKS:
        if differs([name]):
            selection.check(name, f"Makefile: what make {name} runs differs")


SANDBOX_TESTS = re.compile(r"class\s+\w*HelperSandboxTests\b")


def due_checks(root, base, changed, layout, selection):
    """The macOS checks whose inputs changed. The Makefile and the workflows are compared apart."""
    sandbox_tests = set()
    for path in files_under(root, f"{PACKAGE}/Tests", ".swift"):
        if SANDBOX_TESTS.search(read_head(root, path)):
            owner = layout.owner(path)
            if owner:
                sandbox_tests |= {
                    name for name in layout.reach[owner] if layout.targets[name][2].startswith("Tests/")
                }

    for path in changed:
        why = f"{path} changed"
        if layout.unread_import:
            selection.check("test-helper-sandbox", f"{layout.unread_import} has an import the plan cannot read")
        # The files of the checkout no longer hold a test the change deleted, so the base is read too.
        if path.startswith(f"{PACKAGE}/Tests/") and SANDBOX_TESTS.search(read_base(root, base, path) or ""):
            selection.check("test-helper-sandbox", why)
        owner = layout.owner(path) if path.startswith(PACKAGE + "/") else None

        swift_dirs = ("App/", "Helpers/", "UITestFixtures/", UI_TESTS, f"{PACKAGE}/Sources/", f"{PACKAGE}/Tests/")
        if (path.endswith(".swift") and path.startswith(swift_dirs)) or path in (
            f"{PACKAGE}/Package.swift", ".swift-format", "ghostty.pin",
        ):
            selection.check("fmt-check", why)

        if path.startswith(("scripts/", ".github/", "ThirdParty/ghostty-patches/", f"{PACKAGE}/Tests/TestProcessGuard/")) or path in (
            "Makefile", "ghostty.pin", "tart.pin", f"{PACKAGE}/Package.swift",
        ):
            selection.check("test-ci", why)

        # Those two scans run on macOS too, and their self-tests share a file.
        if path in ("scripts/check-private-webkit.sh", "scripts/self-test-lib.sh"):
            selection.check("check-private-webkit", why)
        if path in ("scripts/check-path-names.sh", "scripts/self-test-lib.sh"):
            selection.check("check-path-names", why)

        shared = (
            path.startswith(("Helpers/", "uniterm.xcodeproj/", "Support/ghostty-bin/", "ThirdParty/ghostty-patches/"))
            or path.endswith(".entitlements")
            or path in (
                f"{PACKAGE}/Package.swift", f"{PACKAGE}/Package.resolved", "ghostty.pin", "scripts/build-ghostty.sh",
                "scripts/run-swift-tests.sh",
            )
            or (owner in layout.helper_closure and owner is not None)
        )
        if shared:
            selection.check("test-helper-sandbox", why)
            selection.check("swiftpm-offline-check", why)
        if path in ("scripts/check-pane-command-folder.sh", "scripts/check-sandbox-off.sh") or owner in sandbox_tests:
            selection.check("test-helper-sandbox", why)
        if path == "scripts/swiftpm-offline-check.sh":
            selection.check("swiftpm-offline-check", why)


def ui_reads(root):
    """The repo files the UI tests declare that they read, as (kind, paths)."""
    paths = set()
    for path in files_under(root, "UITests", ".swift"):
        text = read_head(root, path)
        if "RepoFile." in text:
            try:
                reads = swiftsrc.declared_reads(text, swiftsrc.mask(text))
                paths |= {(kind, tuple(found)) for _, kind, found in reads if kind}
            except swiftsrc.Unreadable:
                pass
    return paths


def place(root, base, layout, declared, ui_paths, ui_map, changed, selection):
    """Adds to the selection what each changed path needs, apart from what its contents decide.

    A base of None places the paths by their names alone, against the checkout's targets. With no map,
    a change to app source runs the whole UI suite.
    """
    for path in changed:
        read = package_read = False

        for holder, kind, paths in declared:
            if covers(kind, paths, path):
                read = package_read = True
                owner = layout.owner(holder)
                if owner is None:
                    selection.all_package(f"{holder}, in no target, reads {path}")
                    continue
                for name in layout.dependents(owner):
                    selection.package.setdefault(name, f"reads {path}")

        read = read or any(covers(kind, list(paths), path) for kind, paths in ui_paths)

        if path in EVERYTHING:
            why = f"{path} is {EVERYTHING[path]}"
            selection.everything(why)
        elif path.startswith("ThirdParty/ghostty-patches/"):
            selection.everything(f"{path} is a Ghostty patch")
        elif path == "Makefile" or path.startswith(".github/"):
            continue
        elif path.startswith("uniterm.xcodeproj/"):
            selection.all_ui(f"{path} is the Xcode project")
        elif path.startswith(f"{PACKAGE}/Tests/"):
            owner = layout.owner(path)
            dependents = layout.dependents(BUILT_BY.get(owner, owner)) if owner else []
            if owner and (layout.runs_at_load(owner) or (base and AT_LOAD.search(read_base(root, base, path) or ""))):
                selection.all_package(f"{path} is in {owner}, whose code runs under every test target")
                continue
            if owner is None or (not dependents and layout.targets[owner][0] != "testTarget"):
                selection.everything(f"{path} is in no target that a test target depends on")
                continue
            for name in dependents:
                selection.package.setdefault(name, f"{path} is in {owner}")
            if owner in layout.app_linked:
                selection.all_ui(f"{path} is in {owner}, which the app links")
        elif path.startswith(UI_TESTS):
            continue
        elif path.startswith(SOURCE_FOLDERS) and not path.startswith("Support/Branding/"):
            found, why = ui_map.classes(layout, path) if ui_map else (None, f"{path} is app or package source")
            if found is None:
                selection.all_ui(why)
            for name, reason in (found or {}).items():
                selection.ui.setdefault(name, reason)

            owner = layout.owner(path) if path.startswith(f"{PACKAGE}/Sources/") else None
            if owner is None:
                if not package_read:
                    selection.all_package(f"{path} is in no target, and no package test declares that it reads it")
                continue

            dependents = layout.dependents(owner)
            if layout.runs_at_load(owner) or (base and AT_LOAD.search(read_base(root, base, path) or "")):
                selection.all_package(f"{path} is in {owner}, whose code runs under every test target")
            elif not dependents:
                selection.all_package(f"{path} is in {owner}, which no test target depends on")
            for name in dependents:
                selection.package.setdefault(name, f"{path} is in {owner}")
        elif (
            (path.endswith(".md") and (path.startswith("spec/") or "/" not in path))
            or (path.startswith("docs/") and path != "docs/scripting.md")
            or path.startswith("Support/Branding/")
            or path in NO_TEST_FILES
            or NO_TEST_SCRIPTS.fullmatch(path)
            or read
        ):
            continue
        else:
            why = f"the selection does not recognize {path}"
            selection.everything(why)
            selection.all_checks(why)

    if set(selection.package) >= set(layout.tests):
        first = next((why for name, why in sorted(selection.package.items())), "every target is reached")
        selection.all_package(f"every test target is reached, such as: {first}")


def select(root, base, changed):
    """The tests and macOS checks that the changed paths need, against the base revision."""
    selection = Selection()
    layout = Layout(root)

    try:
        declared = package_reads(root)
    except swiftsrc.Unreadable as problem:
        selection.everything(f"a test's declared reads cannot be read: {problem}")
        selection.all_checks(f"a test's declared reads cannot be read: {problem}")
        declared = []

    tests = UITests(root)
    place(root, base, layout, declared, ui_reads(root), tests.map, changed, selection)

    select_ui(root, base, changed, tests, selection)

    if any(path.startswith(".github/") for path in changed):
        compare_github(root, base, changed, selection)
    if "Makefile" in changed:
        compare_makefile(root, base, selection)
    due_checks(root, base, changed, layout, selection)

    return selection


def everything(why):
    selection = Selection()
    selection.everything(why)
    selection.all_checks(why)
    return selection


def read_numbers(root, path):
    values = {}
    for line in (read_head(root, path) or "").split("\n"):
        fields = line.split()
        if len(fields) == 2 and not line.startswith("#"):
            values[fields[0]] = float(fields[1])
    return values


def recorded_seconds(targets, times):
    """Each target's recorded test time. One with none counts as the mean of the recorded ones."""
    average = sum(times.values()) / len(times) if times else 100
    return {name: times.get(name, average) for name in targets}


def package_groups(targets, times, limit, second=frozenset()):
    """The targets of each package job: one job, or two of about even time past one job's limit.

    With two jobs, the targets named in second all go to the second one.
    """
    cost = recorded_seconds(targets, times)
    if len(targets) < 2 or sum(cost.values()) <= limit:
        return [sorted(targets)]

    groups = [[], [name for name in targets if name in second]]
    for name in sorted(set(targets) - set(groups[1]), key=lambda name: (-cost[name], name)):
        min(groups, key=lambda group: sum(cost[member] for member in group)).append(name)
    return [sorted(group) for group in groups if group]


def log_store_targets(root):
    """The test targets with log store classes, found by the file names the Makefile looks for."""
    return {path.split("/")[3] for path in files_under(root, f"{PACKAGE}/Tests", "LogStoreTests.swift")}


class Jobs:
    """The macOS jobs a selection needs. make test-ci holds the names to what the reports read."""

    def __init__(self, root, selection, ghostty_offline, swiftpm_missed):
        times = read_numbers(root, "scripts/ui-test-class-times.txt")
        package_times = read_numbers(root, "scripts/package-test-times.txt")
        settings = read_numbers(root, "scripts/ci-job-times.txt")
        self.selection = selection
        self.ghostty_offline = ghostty_offline
        self.full = selection.package_all and selection.ui_all
        mark = "" if self.full else ", subset"

        def entry(shard, label, **fields):
            base = {
                "shard": shard, "shards": 1, "label": label + mark, "tests": "", "targets": "",
                "classes": "", "checks_before": "", "checks_after": "",
            }
            base.update(fields)
            return base

        self.package = []
        if selection.package_all:
            self.package = [entry(shard, str(shard), tests="shard") for shard in (0, 1)]
        elif selection.package:
            limit = settings.get("package_job_seconds", 1200)
            # The log store tests belong to the second package job.
            groups = package_groups(sorted(selection.package), package_times, limit, log_store_targets(root))
            self.package = [
                entry(shard, str(shard), tests="planned", targets=" ".join(group))
                for shard, group in enumerate(groups)
            ]

        self.app = []
        seconds = 0
        if selection.ui_all:
            self.app = [entry(shard, str(shard), shards=3) for shard in range(3)]
        elif selection.ui:
            classes = sorted(selection.ui)
            average = sum(times.values()) / len(times) if times else 100
            seconds = sum(times.get(name, average) for name in classes)
            count = max(1, min(3, len(classes), math.ceil(seconds / settings.get("ui_job_seconds", 1800))))
            self.app = [entry(shard, str(shard), shards=count, classes=" ".join(classes)) for shard in range(count)]

        # A small package and UI selection shares one macOS job. The times that decide it are recorded.
        package_seconds = sum(recorded_seconds(selection.package, package_times).values())
        if (
            len(self.package) == 1
            and self.package[0]["tests"] == "planned"
            and len(self.app) == 1
            and selection.ui
            and len(selection.package) <= settings.get("shared_package_targets", 0)
            and settings.get("shared_overhead_seconds", float("inf")) + package_seconds + seconds
            <= settings.get("ui_test_step_seconds", 0)
        ):
            shared = self.package.pop()
            self.app[0].update({name: shared[name] for name in ("tests", "targets")})
            self.app[0]["label"] = "0, package" + mark

        before = " ".join(name for name in CHECKS_BEFORE if name in selection.checks)
        after = " ".join(name for name in CHECKS_AFTER if name in selection.checks)
        self.ghostty_checks = {"checks_before": "", "checks_after": ""}
        self.swiftpm_checks = {"checks_before": "", "checks_after": ""}
        if before or after:
            # A due check joins a macOS job that already starts, and gets one of its own only when none does.
            holder = (self.package or self.app or [None])[0]
            if holder is None and ghostty_offline:
                holder = self.ghostty_checks
            if holder is None and swiftpm_missed:
                holder = self.swiftpm_checks
            if holder is None:
                holder = entry(0, "checks")
                self.package = [holder]
            holder["checks_before"], holder["checks_after"] = before, after

    @property
    def any(self):
        checks = [*self.ghostty_checks.values(), *self.swiftpm_checks.values()]
        return bool(self.package or self.app or any(checks))


def describe(selection, jobs=None):
    lines = []

    if selection.package_all:
        lines.append(f"Package tests: all. Rule: {selection.package_why}")
    elif selection.package:
        lines.append(f"Package tests: {len(selection.package)} target(s).")
        lines += [f"  {name}: {why}" for name, why in sorted(selection.package.items())]
    else:
        lines.append("Package tests: none.")

    if selection.ui_all:
        lines.append(f"UI tests: the full suite. Rule: {selection.ui_why}")
    elif selection.ui:
        lines.append(f"UI tests: {len(selection.ui)} class(es).")
        lines += [f"  {name}: {why}" for name, why in sorted(selection.ui.items())]
    else:
        lines.append("UI tests: none.")

    if selection.checks:
        lines.append("macOS checks in CI:")
        lines += [f"  {name}: {selection.checks[name]}" for name in CHECKS if name in selection.checks]
    else:
        lines.append("macOS checks in CI: none.")

    if jobs:
        named = [f"package ({entry['label']})" for entry in jobs.package] + [f"app ({entry['label']})" for entry in jobs.app]
        lines.append(f"macOS test and check jobs: {', '.join(named) or 'none'}")

    return "\n".join(lines)


def pull_request_labels(repository, number, gh):
    out = subprocess.run(
        [gh, "api", f"repos/{repository}/issues/{number}/labels?per_page=100", "--jq", ".[].name"],
        capture_output=True, text=True,
    )
    return out.stdout.split("\n") if out.returncode == 0 else None


def changed_between(root, revisions):
    out = git(root, "diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--name-only", "-z", revisions, "--")
    if out.returncode != 0:
        return None
    return [path for path in out.stdout.decode("utf-8", errors="surrogateescape").split("\0") if path]


def pull_request_range(root, base, head):
    """The base revision and changed paths of a pull request's checkout, or None for the paths.

    The changes job checks out the merge of the pull request into main, and the selection reads that tree.
    So the changes are what the merge adds to its first parent. A list taken from the branch would miss
    where main has since moved a file the branch changed.
    """
    parents = git(root, "rev-list", "--parents", "-n", "1", "HEAD").stdout.decode().split()
    if len(parents) == 3 and parents[2] == head:
        return parents[1], changed_between(root, f"{parents[1]}..HEAD")

    # A checkout of the branch itself holds the branch's own tree, so its changes are those since it left
    # the base. Any other checkout is a tree that neither range describes.
    if parents[:1] == [head]:
        merge_base = git(root, "merge-base", base, head)
        if merge_base.returncode == 0:
            base = merge_base.stdout.decode().strip()
            return base, changed_between(root, f"{base}..{head}")

    return base, None


def plan_ci(root, environment):
    """The selection and jobs of a CI run. Anything unknown or unreadable runs everything."""
    event = environment.get("GITHUB_EVENT_NAME", "")
    base, head = environment.get("BASE_SHA", ""), environment.get("HEAD_SHA", "")
    known = all(re.fullmatch(r"[0-9a-fA-F]{40}", sha) and set(sha) != {"0"} for sha in (base, head))
    ghostty_cached = environment.get("GHOSTTY_HIT") == "true"
    changed = None

    if known and event == "pull_request":
        base, changed = pull_request_range(root, base, head)
    elif known and event == "push":
        changed = changed_between(root, f"{base}..{head}")

    proof = changed is None or any(
        path in PROOF_INPUTS or (path.startswith("ThirdParty/ghostty-patches/") and path.endswith(".patch"))
        for path in changed
    )

    # A push to main runs no tests. Its jobs only seed the caches that pull requests read.
    if event == "push":
        return Selection(), proof or not ghostty_cached

    if event != "pull_request":
        return everything(f"a {event or 'manual'} run tests everything"), True

    repository, number = environment.get("GITHUB_REPOSITORY", ""), environment.get("PR_NUMBER", "")
    labels = pull_request_labels(repository, number, environment.get("CI_SELECT_GH", "gh")) if number else None
    if labels is None:
        labels = environment.get("PR_LABELS", "").split()
        if number:
            return everything("the pull request's labels could not be read"), True

    if FULL_LABEL in labels:
        return everything(f"the pull request has the {FULL_LABEL} label"), True
    if not changed:
        return everything("the changed files could not be listed"), True

    try:
        return select(root, base, changed), proof or not ghostty_cached
    except Exception as problem:  # A selection that breaks must not let a change through untested.
        print(f"The selection failed: {problem!r}", file=sys.stderr)
        return everything("the selection failed"), True


def run_ci(root, environment):
    selection, ghostty_offline = plan_ci(root, environment)
    missed = environment.get("SWIFTPM_HIT") != "true"
    jobs = Jobs(root, selection, ghostty_offline, missed)

    swiftpm = missed and (jobs.any or environment.get("GITHUB_EVENT_NAME") == "push")
    plan = {
        "package": bool(jobs.package),
        "app": bool(jobs.app),
        "swiftpm": swiftpm,
        "ghostty_offline": jobs.ghostty_offline,
        "full": jobs.full,
    }
    empty = {"shard": 0, "shards": 1, "label": "none"}
    outputs = {
        "plan": json.dumps(plan, separators=(",", ":")),
        "package_matrix": json.dumps({"include": jobs.package or [empty]}, separators=(",", ":")),
        "app_matrix": json.dumps({"include": jobs.app or [empty]}, separators=(",", ":")),
        "ghostty_checks_before": jobs.ghostty_checks["checks_before"],
        "ghostty_checks_after": jobs.ghostty_checks["checks_after"],
        "swiftpm_checks_before": jobs.swiftpm_checks["checks_before"],
        "swiftpm_checks_after": jobs.swiftpm_checks["checks_after"],
        "any_job": "true" if jobs.any else "false",
    }
    outputs.update({name: "true" if value else "false" for name, value in plan.items()})

    text = describe(selection, jobs)
    print(text)

    if environment.get("GITHUB_OUTPUT"):
        with open(environment["GITHUB_OUTPUT"], "a", encoding="utf-8") as handle:
            handle.writelines(f"{name}={value}\n" for name, value in outputs.items())
    if environment.get("GITHUB_STEP_SUMMARY"):
        with open(environment["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as handle:
            handle.write(f"```text\n{text}\n```\n")


def local_range(root, base_ref):
    """The revision the local changes are compared with, the changed paths, and what the range leaves out."""

    def one(*arguments):
        out = git(root, *arguments)
        return out.stdout.decode().strip() if out.returncode == 0 else ""

    others = git(root, "ls-files", "--others", "--exclude-standard", "-z")
    if others.returncode != 0:
        sys.exit("error: git could not list the untracked files, so no test was chosen.")
    untracked = others.stdout.decode("utf-8", errors="surrogateescape")

    if base_ref:
        base = one("merge-base", base_ref, "HEAD")
        if not base:
            sys.exit(f"error: cannot find the merge base of {base_ref} and HEAD. Name a ref that exists.")
        named = f"every change since {one('rev-parse', '--short', base)}, the merge base of {base_ref} and HEAD,"
        left = f"Left out: the commits up to {one('rev-parse', '--short', base)}, and ignored files."
    else:
        base = one("rev-parse", "HEAD")
        if not base:
            sys.exit("error: this checkout has no commit to compare with. Name BASE=<ref>.")
        named = f"uncommitted changes against HEAD {one('rev-parse', '--short', 'HEAD')}"
        ahead = one("rev-list", "--count", "@{upstream}..HEAD")
        left = "Left out: every commit" + (f", including {ahead} ahead of the upstream" if ahead else "")
        left += f", up to \"{one('log', '-1', '--format=%s')}\", and ignored files. Name BASE=<ref> to cover commits."

    tracked = changed_between(root, base)
    if tracked is None:
        sys.exit(f"error: git could not list the changes since {base}, so no test was chosen. Fix the read, or run "
                 "make test-package and make test-app.")
    changed = sorted(set(tracked) | {path for path in untracked.split("\0") if path})

    return base, changed, f"Range: {named}, with untracked files.\n{left}"


def make_environment():
    return {
        name: value for name, value in os.environ.items()
        if name not in ("MAKEFLAGS", "MFLAGS", "MAKELEVEL", "MAKEOVERRIDES")
    }


def runner_choice():
    choice = os.environ.get("UI_TEST_RUNNER", "")
    if choice:
        return choice
    saved = os.environ.get("UNITERM_UI_RUNNER_FILE", os.path.expanduser("~/.local/state/uniterm/ui-test-runner"))
    try:
        with open(saved, encoding="utf-8") as handle:
            return handle.read().strip()
    except OSError:
        return ""


def has_xcode():
    try:
        return subprocess.run(["xcodebuild", "-version"], capture_output=True).returncode == 0
    except OSError:
        return False


def local_commands(selection, kind):
    """The commands that run a local selection, each as an argument list."""
    package, ui, shared = [], [], []

    if kind != "app" and (selection.package_all or selection.package):
        if selection.package_all:
            package = ["test-package"]
        else:
            package = ["test-package-planned", f"PACKAGE_TARGETS={' '.join(sorted(selection.package))}"]

    if kind != "package" and (selection.ui_all or selection.ui):
        if selection.ui_all:
            ui = ["test-app"]
        else:
            ui = ["test-app-shard", "SHARD=0", "SHARDS=1", f"UI_CLASSES={' '.join(sorted(selection.ui))}"]

    commands = []

    if package and not has_xcode():
        if runner_choice() != "vm":
            sys.exit("error: the package tests need Xcode, which this machine lacks, and it has not chosen a VM for "
                     "UI tests. Run make ui-test-setup UI_TEST_RUNNER=vm, or install Xcode.")
        if ui:
            shared = ["scripts/run-ui-tests-in-vm.sh", "test-planned-here", f"PACKAGE_STEP={package[0]}",
                      f"UI_STEP={'test-app-here' if ui[0] == 'test-app' else 'test-app-shard-here'}",
                      *package[1:], *ui[1:]]
            return [shared]
        commands.append(["scripts/run-ui-tests-in-vm.sh", *package])
    elif package:
        commands.append(["make", *package])

    if ui:
        commands.append(["scripts/ui-test-runner.sh", *ui])

    return commands


def run_local(root, arguments):
    parser = argparse.ArgumentParser(prog="ci-select.py local", description="Run the tests the local changes need.")
    parser.add_argument("--base", default="", help="widen the range to every change since its merge base with HEAD")
    parser.add_argument("--kind", choices=("all", "package", "app"), default="all")
    parser.add_argument("--dry-run", action="store_true", help="print the plan and run nothing")
    parser.add_argument("--full-ui", action="store_true", help="run the full UI suite when the plan holds it")
    parser.add_argument("--json", help="also write the selection to this file")
    options = parser.parse_args(arguments)

    base, changed, named = local_range(root, options.base)
    print(named)
    print(f"Changed files: {len(changed)}")

    selection = select(root, base, changed) if changed else Selection()

    if options.kind == "package":
        selection.ui, selection.ui_all = {}, False
    if options.kind == "app":
        selection.package, selection.package_all = {}, False

    print(describe(selection))
    sys.stdout.flush()

    if options.json:
        with open(options.json, "w", encoding="utf-8") as handle:
            json.dump(
                {
                    "package_all": selection.package_all, "package": sorted(selection.package),
                    "ui_all": selection.ui_all, "ui": sorted(selection.ui), "checks": sorted(selection.checks),
                },
                handle,
            )

    if options.dry_run:
        return 0

    if selection.ui_all and not options.full_ui:
        minutes = sum(read_numbers(root, "scripts/ui-test-class-times.txt").values()) / 60
        print(
            f"error: the plan holds the full UI suite, about {minutes:.0f} minutes of recorded test time. "
            "Run it with FULL_UI=1, or run make test-package-changed for the package tests alone.",
            file=sys.stderr,
        )
        return 1

    commands = local_commands(selection, options.kind)
    if not commands:
        print("Nothing to run.")
    for command in commands:
        print(f"Running: {' '.join(command)}", flush=True)
        status = subprocess.run(command, cwd=root, env=make_environment()).returncode
        if status != 0:
            return status

    return 0


# The workflows a file list alone shows to run no test.
UNTESTED_WORKFLOWS = (".github/workflows/nightly.yml", ".github/workflows/rerun-unstarted.yml")


def merged_pull_requests(repository, count, gh):
    """The last pull requests merged into main, oldest first, as (number, merged date, changed paths)."""

    def lines(*arguments):
        out = subprocess.run([gh, "api", *arguments], capture_output=True, text=True)
        if out.returncode != 0:
            sys.exit(f"error: gh could not read from GitHub: {out.stderr.strip()}")
        return [line for line in out.stdout.split("\n") if line]

    # GitHub cannot sort by merge date, so read well past the count by last update, and sort here.
    found = []
    for page in range(1, 2 + math.ceil(count * 2 / 100)):
        found += [
            line.split() for line in lines(
                f"repos/{repository}/pulls?state=closed&base=main&sort=updated&direction=desc&per_page=100&page={page}",
                "--jq", '.[] | select(.merged_at) | "\\(.merged_at) \\(.number)"',
            )
        ]

    pulls = []
    for merged, number in sorted(found)[-count:]:
        files = lines(
            "--paginate", f"repos/{repository}/pulls/{number}/files?per_page=100",
            "--jq", ".[] | .filename, (.previous_filename // empty)",
        )
        pulls.append((int(number), merged[:10], sorted(set(files))))
    return pulls


def median(values):
    ordered = sorted(values)
    middle = len(ordered) // 2
    return ordered[middle] if len(ordered) % 2 else (ordered[middle - 1] + ordered[middle]) / 2


def run_replay(root, arguments):
    """Measures what selection would skip over merged pull requests. It changes nothing."""
    parser = argparse.ArgumentParser(prog="ci-select.py replay", description=run_replay.__doc__)
    parser.add_argument("--count", type=int, default=70, help="how many of the last merged pull requests")
    parser.add_argument("--repo", default="space-armada/uniterm")
    parser.add_argument("--times", default=os.path.relpath(os.path.join(SCRIPTS, "package-test-times.txt")))
    parser.add_argument("--ui-times", default=os.path.relpath(os.path.join(SCRIPTS, "ui-test-class-times.txt")))
    options = parser.parse_args(arguments)

    layout = Layout(root)
    declared, ui_paths = package_reads(root), ui_reads(root)
    times = read_numbers("", os.path.abspath(options.times))
    if not times:
        sys.exit(f"error: {options.times} holds no package test times")
    average = sum(times.values()) / len(times)
    total = sum(times.get(name, average) for name in layout.tests)

    tests = UITests(root)
    ui_times = read_numbers("", os.path.abspath(options.ui_times))
    if not ui_times:
        sys.exit(f"error: {options.ui_times} holds no UI test class times")
    ui_average = sum(ui_times.values()) / len(ui_times)

    def ui_minutes(names):
        return sum(ui_times.get(name, ui_average) for name in names) / 60

    ui_total = ui_minutes(tests.testable)

    def selected(paths, ui_map=None):
        selection = Selection()
        place(root, None, layout, declared, ui_paths, ui_map, paths, selection)
        return selection

    def with_classes(paths, ui_map, forced):
        selection = selected(paths, ui_map)
        # HEAD stands for both sides of a changed UITests file, since a list of files holds no contents.
        select_ui(root, "HEAD", paths, tests, selection)
        if forced:
            selection.all_ui(forced)
        return selection

    pulls = merged_pull_requests(options.repo, options.count, os.environ.get("CI_SELECT_GH", "gh"))
    if not pulls:
        sys.exit(f"error: found no merged pull request in {options.repo}")

    dates = sorted(merged for _, merged, _ in pulls)
    numbers = sorted(number for number, _, _ in pulls)
    print(f"Pull requests: {len(pulls)}, #{numbers[0]} to #{numbers[-1]}, merged {dates[0]} to {dates[-1]}")
    print(f"Tree: {git(root, 'rev-parse', '--short', 'HEAD').stdout.decode().strip() or 'no commit'}, "
          f"{len(layout.tests)} test targets, {total / 60:.1f} minutes of package tests by {options.times}")
    print(f"UI tests: {len(tests.testable)} classes, {ui_total:.1f} minutes by {options.ui_times}")

    # Which of its jobs a Makefile or workflow edit reaches takes both versions of the file, so the
    # replay gives the two bounds.
    for label, forces in (
        ("A Makefile or workflow change forces every package test", True),
        ("No Makefile or workflow change forces one", False),
    ):
        skipped, building, every, none, outside, alone, unknown = [], [], 0, 0, 0, 0, 0
        # For each pull request that needs a build, whether it runs the full UI suite and its UI minutes,
        # without the map and with it. source_after holds those with the map that change app source.
        ui_before, ui_after, source_after = [], [], []
        for _, _, paths in pulls:
            builds = any(not (path.endswith(".md") and (path.startswith("spec/") or "/" not in path)) for path in paths)
            compared = [
                path for path in paths
                if path == "Makefile" or path == ".github/workflows/ci.yml" or path.startswith(".github/actions/")
            ]
            rest = [path for path in paths if path not in compared and path not in UNTESTED_WORKFLOWS]
            selection = selected([path for path in rest if not path.startswith(".github/")])
            forcing = [path for path in rest if path.startswith(".github/") or selected([path]).package_all]
            workflow = ""
            if any(path.startswith(".github/") for path in rest):
                workflow = "a workflow file the selection does not know"
                selection.all_package(workflow)
            if forces and compared:
                workflow = "a Makefile or workflow change"
                selection.all_package(workflow)
                forcing += compared

            if builds:
                named = [path for path in rest if not path.startswith(".github/")]
                before = with_classes(named, None, workflow)
                after = with_classes(named, tests.map, workflow)
                ui_before.append((before.ui_all, ui_total if before.ui_all else ui_minutes(before.ui)))
                ui_after.append((after.ui_all, ui_total if after.ui_all else ui_minutes(after.ui)))
                if any(path.startswith(SOURCE_FOLDERS) and not path.startswith(f"{PACKAGE}/Tests/") for path in paths):
                    source_after.append(ui_after[-1])

            seconds = total if selection.package_all else sum(times.get(name, average) for name in selection.package)
            share = 100 * (1 - seconds / total)
            skipped.append(share)
            if builds:
                building.append(share)
                every += selection.package_all
                none += not (selection.package_all or selection.package)

            source = [
                path for path in forcing
                if path.startswith(SOURCE_FOLDERS) and not path.startswith(f"{PACKAGE}/")
            ]
            outside += bool(source)
            alone += bool(source) and len(source) == len(forcing)
            unknown += any(
                selected([path]).package_why.startswith("the selection does not recognize") for path in forcing
            )

        print(f"{label}:")
        print(f"  {len(building)} need a build. Median share of package test seconds skipped: "
              f"{median(building) if building else 100:.1f}% of those, {median(skipped):.1f}% of all {len(pulls)}.")
        print(f"  Of those that need a build, {every} run every package test and {none} run none.")
        print(f"  Source outside the package forces every package test in {outside}, and alone in {alone}.")
        print(f"  A path this tree does not recognize forces every package test in {unknown}.")
        if not ui_after:
            continue

        minutes = [[spent for _, spent in found] for found in (ui_before, ui_after)]
        print(f"  Median UI minutes of {ui_total:.1f}: {median(minutes[0]):.1f} without the map and "
              f"{median(minutes[1]):.1f} with it. Mean: {sum(minutes[0]) / len(minutes[0]):.1f} and "
              f"{sum(minutes[1]) / len(minutes[1]):.1f}.")
        print(f"  Full UI suite: {sum(full for full, _ in ui_before)} without the map and "
              f"{sum(full for full, _ in ui_after)} with it. No UI test: "
              f"{sum(not spent for spent in minutes[0])} and {sum(not spent for spent in minutes[1])}.")
        if source_after:
            print(f"  Of the {len(source_after)} that change app source, {sum(full for full, _ in source_after)} still "
                  f"run the full UI suite. Their median is {median([spent for _, spent in source_after]):.1f} "
                  "UI minutes.")
        narrowed = [spent for full, spent in source_after if not full]
        if narrowed:
            print(f"  The other {len(narrowed)} run a median of {median(narrowed):.1f} UI minutes, from "
                  f"{min(narrowed):.1f} to {max(narrowed):.1f}.")

    return 0


# `swift package dump-package` names a target's kind its own way.
DUMPED_KINDS = {"regular": "target", "test": "testTarget", "executable": "executableTarget", "binary": "binaryTarget"}


def graph_differences(layout, dump):
    """Where the targets and library products the selection reads differ from SwiftPM's view of them."""
    names = {target["name"] for target in dump["targets"]}
    theirs = {}
    for target in dump["targets"]:
        kind = DUMPED_KINDS.get(target["type"], target["type"])
        named = {
            value[0] for dependency in target["dependencies"]
            for form, value in dependency.items() if form in ("byName", "target")
        }
        folder = target.get("path") or ("Tests/" if kind == "testTarget" else "Sources/") + target["name"]
        theirs[target["name"]] = (kind, sorted(named & names), folder)

    ours = {
        name: (kind, sorted(set(named) & set(layout.targets)), folder)
        for name, (kind, named, folder) in layout.targets.items()
    }

    found = [
        f"target {name}: the selection reads {ours.get(name, 'no target')}, and SwiftPM {theirs.get(name, 'no target')}"
        for name in sorted(set(ours) | set(theirs)) if ours.get(name) != theirs.get(name)
    ]

    listed = {
        product["name"]: sorted(product["targets"]) for product in dump["products"] if "library" in product["type"]
    }
    read = {name: sorted(targets) for name, targets in layout.products.items()}
    found += [
        f"product {name}: the selection reads {read.get(name, 'no product')}, and SwiftPM {listed.get(name, 'no product')}"
        for name in sorted(set(read) | set(listed)) if read.get(name) != listed.get(name)
    ]
    return found


def run_graph(root, arguments):
    parser = argparse.ArgumentParser(prog="ci-select.py graph", description=graph_differences.__doc__)
    parser.add_argument("--check", required=True, help="the JSON that `swift package dump-package` printed")
    options = parser.parse_args(arguments)

    with open(options.check, encoding="utf-8") as handle:
        found = graph_differences(Layout(root), json.load(handle))
    for line in found:
        print(f"error: {line}", file=sys.stderr)
    return 1 if found else 0


def main():
    arguments = sys.argv[1:]
    root = os.environ.get("CI_SELECT_ROOT") or os.path.dirname(SCRIPTS)

    if arguments[:1] == ["ci"]:
        run_ci(root, os.environ)
        return 0
    if arguments[:1] == ["local"]:
        return run_local(root, arguments[1:])
    if arguments[:1] == ["replay"]:
        return run_replay(root, arguments[1:])
    if arguments[:1] == ["graph"]:
        return run_graph(root, arguments[1:])

    print("usage: ci-select.py ci | local [options] | replay [options] | graph --check DUMP", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
