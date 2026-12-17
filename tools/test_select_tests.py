"""Tests for select_tests.py, against real git repositories."""

import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name("select_tests.py")

WIDGET = "testWidgets('w', (tester) async {});\n"
PLAIN = "test('p', () {});\n"

FILES = {
    "app/pubspec.yaml": "name: jeeves\n",
    "app/lib/screens/home.dart": "class Home {}\n",
    "app/lib/screens/other.dart": "class Other {}\n",
    "app/lib/widgets/barrel.dart": "export 'tile.dart';\n",
    "app/lib/widgets/tile.dart": "class Tile {}\n",
    "app/test/helpers/pump.dart": "void pump() {}\n",
    "app/test/models/model_test.dart": PLAIN,
    "app/test/sync/sync_test.dart": PLAIN,
    "app/test/sync/relaunch_test.dart": WIDGET,
    "app/test/screens/home_test.dart": "import 'package:jeeves/screens/home.dart';\n" + WIDGET,
    "app/test/screens/other_test.dart": "import '../../lib/screens/other.dart';\n" + WIDGET,
    "app/test/widgets/tile_test.dart": "import 'package:jeeves/widgets/barrel.dart';\n" + WIDGET,
    "app/test/widgets/helped_test.dart": "import '../helpers/pump.dart';\n" + WIDGET,
    "app/test/integration/home_journey_test.dart": "import 'package:jeeves/screens/home.dart';\n" + WIDGET,
}

ALWAYS = {
    "test/models/model_test.dart",
    "test/sync/relaunch_test.dart",
    "test/sync/sync_test.dart",
}
ALL_UI = {
    "test/screens/home_test.dart",
    "test/screens/other_test.dart",
    "test/widgets/tile_test.dart",
    "test/widgets/helped_test.dart",
}
JOURNEY = "test/integration/home_journey_test.dart"


class SelectTestsTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = pathlib.Path(self._tmp.name)
        self.git("init", "-q", "-b", "main")
        for path, text in FILES.items():
            self.write(path, text)
        self.commit("base")
        self.git("checkout", "-q", "-b", "feature")

    def git(self, *args):
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(["git", *identity, *args], cwd=self.root, check=True)

    def write(self, path, text):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-q", "--no-verify", "-m", message)

    def run_script(self, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--base", "main", *args],
            cwd=self.root,
            capture_output=True,
            text=True,
        )

    def selected(self, *args):
        result = self.run_script(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return set(result.stdout.split())

    def test_nothing_changed_runs_only_the_tests_without_widgets(self):
        self.assertEqual(self.selected(), ALWAYS)

    def test_a_changed_source_file_brings_the_ui_tests_that_import_it(self):
        self.write("app/lib/screens/home.dart", "class Home2 {}\n")
        self.assertEqual(self.selected(), ALWAYS | {"test/screens/home_test.dart"})

    def test_a_relative_import_of_lib_counts(self):
        self.write("app/lib/screens/other.dart", "class Other2 {}\n")
        self.assertEqual(self.selected(), ALWAYS | {"test/screens/other_test.dart"})

    def test_an_export_is_followed(self):
        self.write("app/lib/widgets/tile.dart", "class Tile2 {}\n")
        self.assertEqual(self.selected(), ALWAYS | {"test/widgets/tile_test.dart"})

    def test_a_change_committed_on_the_branch_counts(self):
        self.write("app/lib/screens/home.dart", "class Home2 {}\n")
        self.commit("change home")
        self.assertIn("test/screens/home_test.dart", self.selected())

    def test_a_change_made_on_main_since_the_branch_point_does_not_count(self):
        self.git("checkout", "-q", "main")
        self.write("app/lib/screens/home.dart", "class Home2 {}\n")
        self.commit("main moves on")
        self.git("checkout", "-q", "feature")
        self.assertEqual(self.selected(), ALWAYS)

    def test_a_changed_test_helper_brings_the_ui_tests_that_import_it(self):
        self.write("app/test/helpers/pump.dart", "void pump2() {}\n")
        self.assertEqual(self.selected(), ALWAYS | {"test/widgets/helped_test.dart"})

    def test_a_changed_journey_test_runs(self):
        self.write("app/" + JOURNEY, FILES["app/" + JOURNEY] + "// changed\n")
        self.assertEqual(self.selected(), ALWAYS | {JOURNEY})

    def test_a_new_untracked_journey_test_runs(self):
        self.write("app/test/integration/new_journey_test.dart", WIDGET)
        self.assertIn("test/integration/new_journey_test.dart", self.selected())

    def test_a_deleted_test_is_not_listed(self):
        (self.root / "app/test/models/model_test.dart").unlink()
        self.assertEqual(self.selected(), ALWAYS - {"test/models/model_test.dart"})

    def test_a_dependency_change_brings_every_ui_test(self):
        self.write("app/pubspec.yaml", "name: jeeves\n# bumped\n")
        self.assertEqual(self.selected(), ALWAYS | ALL_UI)

    def test_a_named_test_is_added(self):
        self.assertEqual(self.selected(JOURNEY), ALWAYS | {JOURNEY})
        self.assertEqual(self.selected("app/" + JOURNEY), ALWAYS | {JOURNEY})

    def test_a_named_test_that_does_not_exist_fails(self):
        result = self.run_script("test/integration/nope_test.dart")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")

    def test_a_missing_base_fails(self):
        result = self.run_script("--base", "nowhere")
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
