"""Tests for scripts/version.py.

    python3 scripts/test_version.py
"""
import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import version  # noqa: E402

XCCONFIG = """// Settings
APP_DISPLAY_NAME = DinnerOS
MARKETING_VERSION = 1.0
// CI overrides this with the TestFlight build number.
CURRENT_PROJECT_VERSION = 1
"""


class ParseAndBumpTests(unittest.TestCase):
    def test_parses_three_numbers(self):
        self.assertEqual(version.parse("1.1.0\n"), (1, 1, 0))
        self.assertEqual(version.parse("10.0.12"), (10, 0, 12))

    def test_refuses_anything_else(self):
        for bad in ["1.0", "1.1", "v1.1.0", "1.1.0-beta", "01.1.0", "", "1.1.0.1"]:
            with self.assertRaises(version.VersionError, msg=bad):
                version.parse(bad)

    def test_bumps(self):
        self.assertEqual(version.bump("1.1.0", "patch"), "1.1.1")
        self.assertEqual(version.bump("1.1.9", "patch"), "1.1.10")
        self.assertEqual(version.bump("1.1.3", "minor"), "1.2.0")
        self.assertEqual(version.bump("1.4.3", "major"), "2.0.0")

    def test_bump_needs_a_known_part(self):
        with self.assertRaises(version.VersionError):
            version.bump("1.1.0", "build")


class XcconfigTests(unittest.TestCase):
    def test_reads_marketing_version(self):
        self.assertEqual(version.marketing_version(XCCONFIG), "1.0")
        self.assertIsNone(version.marketing_version("APP = x\n"))

    def test_writes_only_that_line(self):
        updated = version.with_marketing_version(XCCONFIG, "1.1.0")
        self.assertIn("MARKETING_VERSION = 1.1.0\n", updated)
        self.assertEqual(updated.replace("1.1.0", "1.0"), XCCONFIG)

    def test_mismatch_names_both_values(self):
        problem = version.mismatch("1.1.0", XCCONFIG)
        self.assertIn("VERSION says 1.1.0", problem)
        self.assertIn("MARKETING_VERSION says 1.0", problem)
        self.assertIsNone(version.mismatch("1.0", XCCONFIG))
        self.assertIn("no MARKETING_VERSION", version.mismatch("1.0", "X = 1\n"))


class CommandTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.version_path = os.path.join(self.dir.name, "VERSION")
        self.xcconfig_path = os.path.join(self.dir.name, "Shared.xcconfig")
        with open(self.version_path, "w") as f:
            f.write("1.1.0\n")
        with open(self.xcconfig_path, "w") as f:
            f.write(XCCONFIG)

    def tearDown(self):
        self.dir.cleanup()

    def run_main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        old_err, sys.stderr = sys.stderr, err
        try:
            code = version.main(list(argv), self.version_path, self.xcconfig_path, out=out)
        finally:
            sys.stderr = old_err
        return code, out.getvalue(), err.getvalue()

    def files(self):
        with open(self.version_path) as f, open(self.xcconfig_path) as g:
            return f.read(), version.marketing_version(g.read())

    def test_check_fails_with_a_plain_message(self):
        code, _, err = self.run_main("check")
        self.assertEqual(code, 1)
        self.assertIn("VERSION says 1.1.0", err)

    def test_sync_then_check_passes(self):
        self.assertEqual(self.run_main("sync")[0], 0)
        self.assertEqual(self.files(), ("1.1.0\n", "1.1.0"))
        self.assertEqual(self.run_main("check")[0], 0)

    def test_bump_updates_both(self):
        code, out, _ = self.run_main("bump", "minor")
        self.assertEqual((code, out.strip()), (0, "1.2.0"))
        self.assertEqual(self.files(), ("1.2.0\n", "1.2.0"))
        self.run_main("bump", "patch")
        self.assertEqual(self.files(), ("1.2.1\n", "1.2.1"))
        self.run_main("bump", "major")
        self.assertEqual(self.files(), ("2.0.0\n", "2.0.0"))

    def test_set_updates_both(self):
        self.assertEqual(self.run_main("set", "3.4.5")[0], 0)
        self.assertEqual(self.files(), ("3.4.5\n", "3.4.5"))

    def test_bad_input_changes_nothing(self):
        self.assertEqual(self.run_main("bump", "build")[0], 1)
        self.assertEqual(self.run_main("set", "1.2")[0], 1)
        self.assertEqual(self.files(), ("1.1.0\n", "1.0"))
        self.assertEqual(self.run_main("bump")[0], 2)

    def test_a_bad_version_file_is_named(self):
        with open(self.version_path, "w") as f:
            f.write("1.1\n")
        code, _, err = self.run_main("check")
        self.assertEqual(code, 1)
        self.assertIn("1.2.3", err)


class RepositoryTests(unittest.TestCase):
    def test_the_repo_agrees(self):
        current = version.read_version()
        with open(version.XCCONFIG, encoding="utf-8") as f:
            self.assertIsNone(version.mismatch(current, f.read()))


if __name__ == "__main__":
    unittest.main()
