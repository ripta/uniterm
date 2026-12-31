"""Just enough of Swift's lexing and declarations to choose tests from the source.

It is shared by scripts/ci-select.py, which reads what a test declares and names, and by
scripts/check-repo-reads.py, which holds every read of a repo file to the shared helper. It is not a
parser. Comments and the text of string literals are blanked, and declarations are found by the
braces around them. A file whose braces do not balance raises Unreadable, and the selection then runs
everything that file could reach.
"""

import os
import re

IDENTIFIER = re.compile(r"(?<![\w$])[^\W\d]\w*")

BRACKET = re.compile(r"[{}()\[\]]")
# The only characters that can open a comment or a literal, or count an interpolation's parentheses.
# Those that can end a literal, or escape inside it, are apart. mask() jumps between them, which keeps
# it quick over the whole UI test sources.
CODE_MARK = re.compile(r"""[/#"()]""")
STRING_MARK = re.compile(r"""["\\\n]""")
EXTENDED_REGEX = re.compile(r"(#+)/")
# Three quotes open a multiline string only when the line ends after them.
STRING_OPENING = re.compile(r'(#*)("""(?=[ \t]*\r?\n)|")')


class Unreadable(Exception):
    pass


def swift_files(folder):
    """The Swift files under a folder, in path order.

    A folder that is missing or cannot be read raises OSError. os.walk and rglob would pass over it,
    and a check that read nothing there would report that it found nothing wrong.
    """

    def failed(problem):
        raise problem

    return sorted(
        os.path.join(directory, name)
        for directory, _, names in os.walk(folder, onerror=failed)
        for name in names
        if name.endswith(".swift")
    )


def mask(text):
    """The source with comments and string contents blanked, at the same positions and lines.

    The code inside a string's interpolation stays, since it names what it uses.
    """
    out = list(text)
    end = len(text)

    def blank(start, stop):
        for at in range(start, stop):
            if out[at] != "\n":
                out[at] = " "

    def string(at, hashes, triple):
        """Blanks one literal that starts after its opening quote, and returns the position after it."""
        closer = ('"""' if triple else '"') + "#" * hashes
        escape = "\\" + "#" * hashes
        start = at
        while True:
            mark = STRING_MARK.search(text, at)
            if not mark:
                break
            at = mark.start()
            if text.startswith(closer, at):
                blank(start, at)
                return at + len(closer)
            if text.startswith(escape + "(", at):
                blank(start, at)
                at = code(at + len(escape) + 1, interpolation=True)
                start = at
                continue
            if text.startswith(escape, at):
                at += len(escape) + 1
                continue
            if text[at] == "\n" and not triple:
                raise Unreadable("a string that does not end on its line")
            at += 1
        raise Unreadable("a string that never ends")

    def regex(at):
        """Blanks a regex literal that starts here, and returns the position after it, or None.

        A slash opens one only where an expression can start, so a division is left alone.
        """
        extended = EXTENDED_REGEX.match(text, at)
        if extended:
            closer = "/" + extended.group(1)
            stop = text.find(closer, extended.end())
            if stop < 0:
                raise Unreadable("a regex literal that never ends")
            blank(extended.end(), stop)
            return stop + len(closer)

        if text[at] != "/" or at + 1 >= end or text[at + 1] in " \t\n/*=":
            return None
        before = "".join(out[max(0, at - 80) : at]).rstrip()
        if before and before[-1] not in "=(,:[{;!&|?" and not re.search(r"\breturn$", before):
            return None
        stop = at + 1
        while stop < end and text[stop] != "\n":
            if text[stop] == "\\":
                stop += 2
                continue
            if text[stop] == "/":
                blank(at + 1, stop)
                return stop + 1
            stop += 1
        return None

    def code(at, interpolation=False):
        depth = 0
        while True:
            mark = CODE_MARK.search(text, at)
            if not mark:
                at = end
                break
            at = mark.start()
            if text.startswith("//", at):
                stop = text.find("\n", at)
                stop = end if stop < 0 else stop
                blank(at, stop)
                at = stop
                continue
            if text.startswith("/*", at):
                nested, stop = 1, at + 2
                while nested:
                    if stop >= end:
                        raise Unreadable("a comment that never ends")
                    if text.startswith("/*", stop):
                        nested, stop = nested + 1, stop + 2
                    elif text.startswith("*/", stop):
                        nested, stop = nested - 1, stop + 2
                    else:
                        stop += 1
                blank(at, stop)
                at = stop
                continue
            literal = regex(at)
            if literal:
                at = literal
                continue
            opening = STRING_OPENING.match(text, at)
            if opening:
                at = string(opening.end(), len(opening.group(1)), opening.group(2) == '"""')
                continue
            if text[at] == "(":
                depth += 1
            elif text[at] == ")":
                if interpolation and depth == 0:
                    return at + 1
                depth -= 1
            at += 1
        if interpolation:
            raise Unreadable("an interpolation that never ends")
        return at

    code(0)
    return "".join(out)


def depths(masked):
    """For each position, how many braces, and how many parentheses or brackets, are open there."""
    braces, inner = [0] * len(masked), [0] * len(masked)
    brace = group = last = 0
    for mark in BRACKET.finditer(masked):
        at, char = mark.start(), mark.group()
        braces[last:at], inner[last:at] = [brace] * (at - last), [group] * (at - last)
        if char == "}":
            brace -= 1
        elif char in ")]":
            group -= 1
        braces[at], inner[at] = brace, group
        if char == "{":
            brace += 1
        elif char in "([":
            group += 1
        if brace < 0 or group < 0:
            raise Unreadable("a closing brace with no opening one")
        last = at + 1
    braces[last:], inner[last:] = [brace] * (len(masked) - last), [group] * (len(masked) - last)
    if brace or group:
        raise Unreadable("a brace that never closes")
    return braces, inner


MODIFIERS = (
    r"public|internal|private|fileprivate|open|package|final|static|override|mutating|nonmutating|"
    r"nonisolated|convenience|required|lazy|weak|unowned|indirect|dynamic|optional|prefix|postfix|"
    r"infix|consuming|borrowing|class(?=\s+(?:func|var|override|final))"
)
# A declaration starts a line, or follows a brace or a semicolon on one. An attribute's arguments may
# hold parentheses of their own.
ATTRIBUTE = r"@\w+(?:\((?:[^()\n]|\((?:[^()\n]|\([^()\n]*\))*\))*\))?"
DECLARATION = re.compile(
    r"(?:^|(?<=[{;}]))[ \t]*(?:" + ATTRIBUTE + r"[ \t]+)*(?P<modifiers>(?:(?:" + MODIFIERS + r")(?:\([\w]+\))?[ \t]+)*)"
    r"(?P<keyword>func|var|let|init|deinit|subscript|case|class|struct|enum|protocol|extension|actor|typealias|"
    r"associatedtype)(?![\w$])",
    re.MULTILINE,
)
TYPES = ("class", "struct", "enum", "protocol", "extension", "actor")
KEYWORD = re.compile(
    r"(?<![\w.`#$@])(?:func|var|let|init|subscript|case|class|struct|enum|protocol|extension|actor|typealias|"
    r"associatedtype)(?![\w$`:])"
)


class Declaration:
    def __init__(self, keyword, modifiers, names, start, stop, members=None, inherits=()):
        self.keyword = keyword
        self.modifiers = modifiers
        self.names = names
        self.start = start
        self.stop = stop
        # The declarations inside a type, and None for anything else.
        self.members = members
        self.inherits = inherits

    @property
    def private(self):
        return bool(re.search(r"\b(?:private|fileprivate)\b(?!\(set\))", self.modifiers))


def names_of(keyword, rest):
    if keyword in ("init", "deinit", "subscript"):
        return []
    if keyword == "func":
        found = re.match(r"\s*(?:`(\w+)`|([^\W\d]\w*))", rest)
        return [found.group(1) or found.group(2)] if found else []
    if keyword == "case":
        return [part.strip().split("(")[0].split("=")[0].strip() for part in split_top(rest.split("\n")[0])]
    if keyword in ("var", "let"):
        if rest.lstrip().startswith("("):
            return IDENTIFIER.findall(rest.split(")")[0])
        found = re.match(r"\s*`?([^\W\d]\w*)", rest)
        if not found:
            return []
        # One declaration may name several, as `let a = 1, b = 2` does.
        parts = split_top(first_statement(rest))[1:]
        more = [re.match(r"\s*`?([^\W\d]\w*)`?\s*(?::|=|$)", part) for part in parts]
        return [found.group(1)] + [name.group(1) for name in more if name]
    found = re.match(r"\s*([^\W\d][\w.]*)", rest)
    return [found.group(1).split(".")[-1]] if found else []


def first_statement(text):
    """The text up to the first line end or semicolon that no bracket holds open."""
    depth = 0
    for at, char in enumerate(text):
        if char in "([{":
            depth += 1
        elif char in ")]}":
            depth -= 1
            if depth < 0:
                return text[:at]
        elif char in "\n;" and depth == 0 and not text[:at].rstrip().endswith(","):
            return text[:at]
    return text


def split_top(text):
    parts, depth, last = [], 0, 0
    for at, char in enumerate(text):
        if char in "([<{":
            depth += 1
        elif char in ")]>}":
            depth -= 1
        elif char == "," and depth == 0:
            parts.append(text[last:at])
            last = at + 1
    parts.append(text[last:])
    return [part for part in parts if part.strip()]


def declarations(masked):
    """The top-level declarations of a masked source, each type with its members."""
    braces, inner = depths(masked)

    def at_depth(start, stop, depth):
        found = [
            match
            for match in DECLARATION.finditer(masked, start, stop)
            if braces[match.start("keyword")] == depth and inner[match.start("keyword")] == 0
        ]
        result = []
        for index, match in enumerate(found):
            keyword, modifiers = match.group("keyword"), match.group("modifiers")
            end = found[index + 1].start() if index + 1 < len(found) else stop
            members, inherits = None, ()
            names = names_of(keyword, masked[match.end() : end])
            if keyword in TYPES:
                opening = masked.find("{", match.end(), end)
                if opening < 0:
                    raise Unreadable(f"a {keyword} with no body")
                closing = opening + 1
                while closing < end and not (masked[closing] == "}" and braces[closing] == depth):
                    closing += 1
                header = masked[match.end() : opening]
                clause = re.match(r"\s*[\w.]+(?:\s*<[^>]*>)?\s*:(.*?)(?:\bwhere\b|$)", header, re.DOTALL)
                if clause:
                    inherits = tuple(part.strip().split(".")[-1] for part in split_top(clause.group(1)))
                members = at_depth(opening + 1, closing, depth + 1)
            result.append(Declaration(keyword, modifiers, names, match.start(), end, members, inherits))
        return result

    return at_depth(0, len(masked), 0)


def unattributed(masked, declared):
    """What a source declares that no name can stand for, so nothing can say who uses it.

    A declaration keyword that was not read as one, a top-level or extension function with no
    identifier for a name, such as an operator, and an extension with no member read from it.
    """
    braces, inner = depths(masked)
    read = [(match.start(), match.end()) for match in DECLARATION.finditer(masked)]
    reasons = []
    bodies = [(0, len(masked), 0)]

    def walk(declarations, owner):
        for declaration in declarations:
            if declaration.keyword == "func" and not declaration.names and owner in (None, "extension"):
                reasons.append("a function with no name, such as an operator")
            if declaration.members is None:
                continue
            if declaration.keyword == "extension" and not declaration.members:
                reasons.append("an extension with no member the plan can read")
            opening = masked.find("{", declaration.start)
            bodies.append((opening + 1, declaration.stop, braces[opening] + 1))
            walk(declaration.members, declaration.keyword)

    walk(declared, None)

    for start, stop, depth in bodies:
        for match in KEYWORD.finditer(masked, start, stop):
            at = match.start()
            if braces[at] != depth or inner[at] != 0:
                continue
            if not any(first <= at < last for first, last in read):
                reasons.append(f"a `{match.group(0)}` the plan cannot read as a declaration")

    return reasons


READ = re.compile(r"\bRepoFile\b")
LITERAL = r'"((?:[^"\\\n]|\\["\\])*)"'
CALL = re.compile(
    r"\s*\.\s*(?:(file|folder)\s*\(\s*" + LITERAL + r"\s*\)"
    r"|(generated)\s*\(\s*" + LITERAL + r"\s*,\s*from:\s*\[((?:\s*" + LITERAL + r"\s*,?)+)\s*\]\s*\))"
)


def declared_reads(text, masked):
    """Each use of the shared read helper in a source.

    Yields (position, kind, paths). The paths are what a change must touch to reach the test: the file
    or folder itself, or a generated read's inputs. A use that is not a call with literal paths yields
    the kind None, and so does the helper named for any other reason.
    """
    for match in READ.finditer(masked):
        call = CALL.match(text, match.end())
        if not call:
            yield match.start(), None, []
        elif call.group(1):
            yield match.start(), call.group(1), [call.group(2)]
        else:
            yield match.start(), "generated", [call.group(4), *re.findall(LITERAL, call.group(5))]
