#!/usr/bin/env python3
"""Print the Flutter test files an engineer should run for this branch.

CI runs the whole suite; this is the local subset:

* every test under test/database/ and test/sync/;
* every other test outside test/integration/ that declares no testWidgets;
* a UI (testWidgets) test when it changed, or when something it imports did;
* a journey test (test/integration/) when it changed;
* any test file named as an argument.

"Changed" is measured from the merge base with --base to the working tree,
untracked files included. "Imports" means directly: exports, parts and test
helpers are followed, but not what a source file under lib/ imports in turn,
which would pull in nearly every UI test for nearly every change.

Paths are printed relative to app/, one per line.
"""

import argparse
import os
import pathlib
import posixpath
import re
import subprocess
import sys

DIRECTIVE = re.compile(r"^\s*(import|export|part)\s+(?!of\b)([^;]+);", re.MULTILINE)
QUOTED = re.compile(r"""['"]([^'"]+)['"]""")
WIDGET_TEST = re.compile(r"\btestWidgets\b")

ALWAYS_RUN = ("test/database/", "test/sync/")

# A change to any of these can alter every widget's behaviour without an import
# naming it.
AFFECTS_EVERY_UI_TEST = (
    "pubspec.yaml",
    "pubspec.lock",
    "assets/",
    "test/flutter_test_config.dart",
    "test/bundle/",
)


def git(root, *args):
    result = subprocess.run(["git", *args], cwd=root, capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"select_tests: git {' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout


def changed_files(root, base):
    """Paths relative to app/ that differ from where this branch left base."""
    fork = git(root, "merge-base", base, "HEAD").strip()
    tracked = git(root, "diff", "--name-only", "--no-renames", "-z", fork, "--", "app")
    untracked = git(root, "ls-files", "--others", "--exclude-standard", "-z", "--", "app")
    return {p.removeprefix("app/") for p in (tracked + untracked).split("\0") if p}


def references(app, path, package):
    """(directive, target) for each file under app/ that `path` names."""
    try:
        text = (app / path).read_text(encoding="utf-8")
    except FileNotFoundError:
        return
    for directive, body in DIRECTIVE.findall(text):
        for uri in QUOTED.findall(body):
            if uri.startswith(f"package:{package}/"):
                yield directive, "lib/" + uri.split("/", 1)[1]
            elif ":" not in uri and uri.endswith(".dart"):
                yield directive, posixpath.normpath(posixpath.join(posixpath.dirname(path), uri))


def imported_by(app, test, package):
    """The test, what it imports, and what those files stand for."""
    seen = {test}
    queue = [test]
    while queue:
        path = queue.pop()
        for directive, target in references(app, path, package):
            # A helper's imports are the test's own; a lib file's are not.
            if target in seen or (path.startswith("lib/") and directive == "import"):
                continue
            seen.add(target)
            queue.append(target)
    return seen


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", default="origin/main", help="branch to compare with")
    parser.add_argument("tests", nargs="*", help="further test files to run")
    args = parser.parse_args()

    root = pathlib.Path(git(".", "rev-parse", "--show-toplevel").strip())
    app = root / "app"
    name = re.search(r"^name:\s*(\S+)", (app / "pubspec.yaml").read_text(), re.MULTILINE)
    package = name.group(1)

    named = set()
    for test in args.tests:
        relative = test.removeprefix("app/")
        if not (app / relative).is_file():
            sys.exit(f"select_tests: no such test: {test}")
        named.add(relative)

    changed = changed_files(root, args.base)
    every_ui_test = any(path.startswith(AFFECTS_EVERY_UI_TEST) for path in changed)

    selected = set(named)
    for directory, _, files in os.walk(app / "test"):
        for file in files:
            if not file.endswith("_test.dart"):
                continue
            path = pathlib.Path(directory, file)
            test = path.relative_to(app).as_posix()
            if test in changed:
                selected.add(test)
            elif test.startswith("test/integration/"):
                continue
            elif test.startswith(ALWAYS_RUN) or not WIDGET_TEST.search(
                path.read_text(encoding="utf-8")
            ):
                selected.add(test)
            elif every_ui_test or imported_by(app, test, package) & changed:
                selected.add(test)

    print("\n".join(sorted(selected)))


if __name__ == "__main__":
    main()
