#!/usr/bin/env python3
import subprocess
import unittest
from pathlib import Path


ROOT_DIR = Path(__file__).resolve().parent.parent


class CliEntrypointTest(unittest.TestCase):
    def run_cmd(self, *args):
        return subprocess.run(
            list(args),
            cwd=str(ROOT_DIR),
            text=True,
            capture_output=True,
            check=False,
        )

    def test_eth2qs_help_and_unknown_command(self):
        wrapper = str(ROOT_DIR / "scripts" / "eth2qs.sh")
        for args in (("help",), ()):
            completed = self.run_cmd(wrapper, *args)
            self.assertEqual(completed.returncode, 0, msg=completed.stderr)
            self.assertIn("Usage: ./scripts/eth2qs.sh", completed.stdout)
        completed = self.run_cmd(wrapper, "no-such-command")
        self.assertEqual(completed.returncode, 1)
        self.assertIn("Unknown command", completed.stderr)

    def test_install_sh_help_and_unknown_option(self):
        installer = str(ROOT_DIR / "install.sh")
        help_result = self.run_cmd("bash", installer, "--help")
        self.assertEqual(help_result.returncode, 0, msg=help_result.stderr)
        self.assertIn("--interactive", help_result.stdout)
        unknown = self.run_cmd("bash", installer, "--definitely-unknown")
        self.assertEqual(unknown.returncode, 2)
        self.assertIn("Unknown option", unknown.stdout + unknown.stderr)

    def test_debug_rejects_invalid_line_counts(self):
        debug = str(ROOT_DIR / "install" / "utils" / "debug.sh")
        for value in ("0", "-1", "10001"):
            with self.subTest(value=value):
                completed = self.run_cmd(debug, "--lines", value, "--json")
                self.assertEqual(completed.returncode, 2, msg=completed.stderr)
                self.assertIn("--lines must be between", completed.stderr)


if __name__ == "__main__":
    unittest.main()
