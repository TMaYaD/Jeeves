"""Tests for bundle_tests.py, against a throwaway app tree."""

import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPT = pathlib.Path(__file__).with_name("bundle_tests.py")

PLAIN = "void main() {}\n"


class BundleTestsTest(unittest.TestCase):
    def setUp(self):
        self._directory = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self._directory.name)
        (self.root / "tools").mkdir()
        shutil.copy(SCRIPT, self.root / "tools" / SCRIPT.name)
        self.app = self.root / "app"
        self.write("lib/native.dart", "const channel = MethodChannel('jeeves/folder');\n")
        self.write("test/bundle/slow_files.tsv", "# seconds\n")

    def tearDown(self):
        self._directory.cleanup()

    def write(self, path, text):
        target = self.app / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")

    def run_script(self, *args):
        return subprocess.run(
            [sys.executable, str(self.root / "tools" / SCRIPT.name), *args],
            capture_output=True,
            text=True,
        )

    def printed(self, *args):
        result = self.run_script(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.split()

    def bundled_files(self, bundle):
        return re.findall(r'testFile\("([^"]+)"', (self.app / bundle).read_text(encoding="utf-8"))

    def test_every_file_is_run_exactly_once(self):
        files = {f"test/models/m{index:02d}_test.dart" for index in range(30)}
        for path in files:
            self.write(path, PLAIN)
        self.write("test/models/helper.dart", PLAIN)

        printed = self.printed()

        run = [path for bundle in printed for path in self.bundled_files(bundle)]
        self.assertEqual(sorted(run), sorted(files))
        self.assertGreater(len(printed), 1)

    def test_a_file_that_cannot_share_a_process_is_printed_as_itself(self):
        self.write("test/a_test.dart", PLAIN)
        self.write("test/marked_test.dart", "// bundle: alone — keeps process state.\n" + PLAIN)
        self.write("test/tagged_test.dart", "@Tags(['measurement'])\nlibrary;\n" + PLAIN)
        self.write("test/vm_only_test.dart", "@TestOn('!browser')\nlibrary;\n" + PLAIN)

        printed = self.printed()

        self.assertIn("test/marked_test.dart", printed)
        self.assertIn("test/tagged_test.dart", printed)
        bundles = [path for path in printed if path.startswith("build/")]
        self.assertEqual(len(bundles), 1)
        self.assertEqual(self.bundled_files(bundles[0]), ["test/a_test.dart", "test/vm_only_test.dart"])

    def test_named_files_are_the_only_ones_bundled(self):
        self.write("test/a_test.dart", PLAIN)
        self.write("test/b_test.dart", PLAIN)

        printed = self.printed("test/b_test.dart")

        self.assertEqual([self.bundled_files(bundle) for bundle in printed], [["test/b_test.dart"]])

    def test_a_file_named_two_ways_is_bundled_once(self):
        self.write("test/a_test.dart", PLAIN)

        printed = self.printed("./test/a_test.dart", "test/a_test.dart")

        self.assertEqual([self.bundled_files(bundle) for bundle in printed], [["test/a_test.dart"]])

    @unittest.skipIf(sys.platform == "win32", "Windows cannot name a file this way")
    def test_a_path_is_written_into_the_bundle_as_valid_dart(self):
        self.write("test/owner's \"$x\"_test.dart", PLAIN)

        (bundle,) = self.printed()

        source = (self.app / bundle).read_text(encoding="utf-8")
        self.assertIn('test/owner%27s%20%22%24x%22_test.dart" as file_0;', source)
        self.assertIn('testFile("test/owner\'s \\"\\$x\\"_test.dart", file_0.main', source)

    def test_bundles_are_written_where_python_has_msvcrt_but_no_fcntl(self):
        self.write("test/a_test.dart", PLAIN)
        script = self.root / "tools" / SCRIPT.name
        without_fcntl = (
            "import runpy, sys, types; sys.modules['fcntl'] = None; "
            "sys.modules['msvcrt'] = types.SimpleNamespace(LK_LOCK=1, locking=lambda fd, mode, size: print('locked', file=sys.stderr)); "
            f"sys.argv = [{str(script)!r}]; runpy.run_path({str(script)!r}, run_name='__main__')"
        )

        result = subprocess.run([sys.executable, "-c", without_fcntl], capture_output=True, text=True)

        self.assertEqual(result.returncode, 0, result.stderr)
        (bundle,) = result.stdout.split()
        self.assertEqual(self.bundled_files(bundle), ["test/a_test.dart"])
        self.assertIn("locked", result.stderr)

    def test_a_named_path_whose_dot_dot_climbs_out_of_a_link_is_refused(self):
        self.write("test/x_test.dart", PLAIN)
        self.write("test/deep/x_test.dart", PLAIN)
        self.write("test/deep/inner/keep.dart", PLAIN)
        (self.app / "test/link").symlink_to(self.app / "test/deep/inner")

        result = self.run_script("test/link/../x_test.dart")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("test/link/../x_test.dart", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_a_file_on_another_drive_runs_as_itself_by_its_absolute_path(self):
        self.write("test/a_test.dart", PLAIN)
        outside = self.root.resolve() / "elsewhere_test.dart"
        outside.write_text(PLAIN, encoding="utf-8")
        script = self.root / "tools" / SCRIPT.name

        across_drives = (
            "import os, runpy, sys; "
            "os.path.relpath = lambda path, start=None: (_ for _ in ()).throw(ValueError('another drive')); "
            f"sys.argv = [{str(script)!r}, {str(outside)!r}, 'test/a_test.dart']; "
            f"runpy.run_path({str(script)!r}, run_name='__main__')"
        )

        result = subprocess.run([sys.executable, "-c", across_drives], capture_output=True, text=True)

        self.assertEqual(result.returncode, 0, result.stderr)
        bundle, printed_outside = result.stdout.split()
        self.assertEqual(self.bundled_files(bundle), ["test/a_test.dart"])
        self.assertEqual(printed_outside, outside.as_posix())

    def test_a_channel_name_the_bundle_cannot_hold_is_left_out_and_said_so(self):
        self.write(
            "test/a_test.dart",
            "const c = MethodChannel('a\\'b');\n/// MethodChannel('\n/// jeeves/two_lines')\n" + PLAIN,
        )

        result = self.run_script()

        self.assertEqual(result.returncode, 0, result.stderr)
        (bundle,) = result.stdout.split()
        source = (self.app / bundle).read_text(encoding="utf-8")
        self.assertIn("'jeeves/folder',", source)
        self.assertNotIn("a\\',", source)
        self.assertNotIn("two_lines", source)
        self.assertIn("channel 'a\\\\' is not reset", result.stderr)
        self.assertIn("jeeves/two_lines", result.stderr)

    def test_a_named_file_that_does_not_exist_is_refused(self):
        result = self.run_script("test/missing_test.dart")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("test/missing_test.dart", result.stderr)

    def test_slow_files_are_spread_over_the_bundles(self):
        for index in range(40):
            self.write(f"test/models/m{index:02d}_test.dart", PLAIN)
        slow = [f"test/integration/slow{index}_test.dart" for index in range(5)]
        for path in slow:
            self.write(path, PLAIN)
        self.write("test/bundle/slow_files.tsv", "".join(f"30\t{path}\n" for path in slow))

        printed = self.printed()

        holding = [sum(path in slow for path in self.bundled_files(bundle)) for bundle in printed]
        self.assertEqual((sum(holding), max(holding)), (5, 1))

    def test_a_bundle_names_the_plugin_channels_the_code_uses(self):
        self.write("test/a_test.dart", "const c = MethodChannel(\n  'plugins.flutter.io/path_provider');\n" + PLAIN)

        (bundle,) = self.printed()

        source = (self.app / bundle).read_text(encoding="utf-8")
        self.assertIn("'jeeves/folder',", source)
        self.assertIn("'plugins.flutter.io/path_provider',", source)

    def test_another_selection_leaves_the_bundles_of_a_run_in_progress_alone(self):
        for index in range(10):
            self.write(f"test/a/a{index}_test.dart", PLAIN)
            self.write(f"test/b/b{index}_test.dart", PLAIN)
        first_selection = [f"test/a/a{index}_test.dart" for index in range(10)]
        first = self.printed(*first_selection)
        first_sources = [(self.app / bundle).read_text(encoding="utf-8") for bundle in first]

        second = self.printed(*[f"test/b/b{index}_test.dart" for index in range(10)])

        self.assertFalse(set(first) & set(second))
        self.assertEqual(
            [(self.app / bundle).read_text(encoding="utf-8") for bundle in first], first_sources
        )
        self.assertEqual(self.printed(*first_selection), first)

    def test_bundles_no_run_can_still_be_using_are_removed(self):
        self.write("test/a_test.dart", PLAIN)
        self.write("test/b_test.dart", PLAIN)
        (old,) = self.printed("test/a_test.dart")
        old_directory = (self.app / old).parent
        two_days_ago = time.time() - 2 * 24 * 60 * 60
        os.utime(old_directory, (two_days_ago, two_days_ago))

        self.printed("test/b_test.dart")

        self.assertFalse(old_directory.exists())

    def test_a_file_named_by_its_absolute_path_is_bundled_as_the_apps_own(self):
        self.write("test/a_test.dart", PLAIN)

        (bundle,) = self.printed(str((self.app / "test/a_test.dart").resolve()), "test/a_test.dart")

        self.assertEqual(self.bundled_files(bundle), ["test/a_test.dart"])

    def test_a_file_outside_the_app_is_printed_as_itself(self):
        (self.root / "elsewhere_test.dart").write_text(PLAIN, encoding="utf-8")
        self.write("test/a_test.dart", PLAIN)

        bundle, outside = self.printed(str(self.root.resolve() / "elsewhere_test.dart"), "test/a_test.dart")

        self.assertEqual(self.bundled_files(bundle), ["test/a_test.dart"])
        self.assertEqual(outside, "../elsewhere_test.dart")

    @unittest.skipIf(sys.platform == "win32", "Windows cannot name a file this way")
    def test_a_name_that_cannot_be_kept_on_one_line_is_refused(self):
        self.write("test/fine_test.dart", PLAIN)
        for name in ("test/a\nb_test.dart", "test/a\rb_test.dart", "test/a\tb_test.dart", "test/a\u2028b_test.dart", "test/a\x85b_test.dart"):
            self.write(name, "// bundle: alone\n" + PLAIN)

            result = self.run_script()

            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            self.assertIn(repr(name), result.stderr)
            (self.app / name).unlink()

    def test_a_report_rewrites_the_slow_file_table(self):
        events = [
            {"type": "testStart", "time": 0, "test": {"id": 1, "name": "test/a_test.dart quick"}},
            {"type": "testDone", "time": 300, "testID": 1},
            {"type": "testStart", "time": 300, "test": {"id": 2, "name": "test/b_test.dart slow one"}},
            {"type": "testDone", "time": 2400, "testID": 2},
            {"type": "testStart", "time": 2400, "test": {"id": 3, "name": "test/b_test.dart slow two"}},
            {"type": "testDone", "time": 4500, "testID": 3},
        ]
        report = self.root / "report.json"
        report.write_text("\n".join(json.dumps(event) for event in events), encoding="utf-8")

        result = self.run_script("--record-slow-files", str(report))

        self.assertEqual(result.returncode, 0, result.stderr)
        table = (self.app / "test/bundle/slow_files.tsv").read_text(encoding="utf-8")
        rows = [line for line in table.splitlines() if not line.startswith("#")]
        self.assertEqual(rows, ["4\ttest/b_test.dart"])

    def test_a_report_cannot_write_a_table_the_next_run_cannot_read(self):
        self.write("test/a_test.dart", PLAIN)
        events = []
        for index, name in enumerate(("test/a\rb_test.dart", "test/a\nb_test.dart", "test/a\tb_test.dart", "test/a\u2028b_test.dart", "test/a\x85b_test.dart")):
            events.append({"type": "testStart", "time": 0, "test": {"id": index, "name": f"{name} slow"}})
            events.append({"type": "testDone", "time": 3000, "testID": index})
        events.append({"type": "testStart", "time": 0, "test": {"id": 9, "name": "test/a_test.dart slow"}})
        events.append({"type": "testDone", "time": 3000, "testID": 9})
        report = self.root / "report.json"
        report.write_text("\n".join(json.dumps(event) for event in events), encoding="utf-8")

        self.assertEqual(self.run_script("--record-slow-files", str(report)).returncode, 0)

        table = (self.app / "test/bundle/slow_files.tsv").read_text(encoding="utf-8")
        self.assertEqual([row for row in table.splitlines() if not row.startswith("#")], ["3\ttest/a_test.dart"])
        self.assertEqual(len(self.printed()), 1)

    def test_a_report_keeps_a_path_with_a_space_whole(self):
        events = [
            {"type": "testStart", "time": 0, "test": {"id": 1, "name": "test/my tests/a_test.dart slow"}},
            {"type": "testDone", "time": 3000, "testID": 1},
        ]
        report = self.root / "report.json"
        report.write_text("\n".join(json.dumps(event) for event in events), encoding="utf-8")

        result = self.run_script("--record-slow-files", str(report))

        self.assertEqual(result.returncode, 0, result.stderr)
        table = (self.app / "test/bundle/slow_files.tsv").read_text(encoding="utf-8")
        rows = [line for line in table.splitlines() if not line.startswith("#")]
        self.assertEqual(rows, ["3\ttest/my tests/a_test.dart"])


if __name__ == "__main__":
    unittest.main()
