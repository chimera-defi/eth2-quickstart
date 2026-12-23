#!/usr/bin/env python3
import importlib.util
import json
import subprocess
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch


ROOT_DIR = Path(__file__).resolve().parent.parent
MODULE_PATH = ROOT_DIR / "install" / "utils" / "monitor_common.py"
SPEC = importlib.util.spec_from_file_location("monitor_common", MODULE_PATH)
monitor_common = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(monitor_common)


def completed(stdout="", returncode=0):
    return SimpleNamespace(stdout=stdout, stderr="", returncode=returncode)


class ServiceStatusTest(unittest.TestCase):
    def status(self, responses):
        calls = []

        def fake_run(command, *, cwd=None):
            key = command[1]
            if key == "show":
                return completed("", returncode=1)  # force the per-unit fallback path
            calls.append(command)
            return responses[key]

        with patch.object(monitor_common, "run", side_effect=fake_run):
            result = monitor_common.service_statuses(["cl"])["cl"]
        return result, calls

    def test_missing_or_failed_unit_query_is_not_installed(self):
        result, calls = self.status(
            {"list-unit-files": completed("", returncode=1)}
        )
        self.assertEqual(result, "not_installed")
        self.assertEqual(len(calls), 1)
        result, _ = self.status(
            {"list-unit-files": completed("other.service enabled enabled\n")}
        )
        self.assertEqual(result, "not_installed")

    def test_failed_active_enabled_and_disabled_states(self):
        result, calls = self.status(
            {
                "list-unit-files": completed("cl.service enabled enabled\n"),
                "is-failed": completed("", returncode=0),
            }
        )
        self.assertEqual(result, "failed")
        self.assertEqual([call[1] for call in calls], ["list-unit-files", "is-failed"])

        result, _ = self.status(
            {
                "list-unit-files": completed("cl.service enabled enabled\n"),
                "is-failed": completed("", returncode=1),
                "is-active": completed("", returncode=0),
            }
        )
        self.assertEqual(result, "running")

        result, _ = self.status(
            {
                "list-unit-files": completed("cl.service enabled enabled\n"),
                "is-failed": completed("", returncode=1),
                "is-active": completed("", returncode=3),
                "is-enabled": completed("", returncode=0),
            }
        )
        self.assertEqual(result, "stopped")

        result, _ = self.status(
            {
                "list-unit-files": completed("cl.service enabled enabled\n"),
                "is-failed": completed("", returncode=1),
                "is-active": completed("", returncode=3),
                "is-enabled": completed("", returncode=1),
            }
        )
        self.assertEqual(result, "disabled")


class ListeningPortsTest(unittest.TestCase):
    SS_OUTPUT = (
        "LISTEN 0 4096 127.0.0.1:8551 0.0.0.0:* users:((\"geth\",pid=4242,fd=7))\n"
        "LISTEN 0 4096 127.0.0.1:5052 0.0.0.0:* users:((\"beacon\",pid=5151,fd=8))\n"
        "LISTEN 0 4096 127.0.0.1:6060\n"
    )

    def test_parses_addresses_and_filters_by_pid(self):
        with patch.object(monitor_common, "run", return_value=completed(self.SS_OUTPUT)):
            all_ports = monitor_common.listening_ports()
            filtered = monitor_common.listening_ports(pid=4242)

        self.assertEqual(len(all_ports), 2)
        self.assertEqual(all_ports[0]["local_address"], "127.0.0.1:8551")
        self.assertEqual(all_ports[0]["peer_address"], "0.0.0.0:*")
        self.assertEqual(len(filtered), 1)
        self.assertEqual(filtered[0]["local_address"], "127.0.0.1:8551")

    def test_ss_failure_returns_empty_list(self):
        with patch.object(monitor_common, "run", return_value=completed("", returncode=1)):
            self.assertEqual(monitor_common.listening_ports(), [])

    def test_snapshot_filters_by_pid_without_running_ss(self):
        with patch.object(monitor_common, "run", return_value=completed(self.SS_OUTPUT)):
            snapshot = monitor_common.listening_ports()
        with patch.object(monitor_common, "run", side_effect=AssertionError("ss should not run")):
            filtered = monitor_common.listening_ports(pid=4242, snapshot=snapshot)
            all_ports = monitor_common.listening_ports(snapshot=snapshot)
        self.assertEqual([item["local_address"] for item in filtered], ["127.0.0.1:8551"])
        self.assertEqual(len(all_ports), 2)


class ParseJsonCommandTest(unittest.TestCase):
    def test_returns_dict_for_valid_json_even_on_nonzero_exit(self):
        with patch.object(monitor_common, "run", return_value=completed('{"status": "fail"}', returncode=1)):
            self.assertEqual(
                monitor_common.parse_json_command(["doctor", "--json"]),
                {"status": "fail"},
            )

    def test_rejects_empty_invalid_and_non_object_json(self):
        for stdout in ("", "   ", "{bad json", "[1, 2, 3]"):
            with patch.object(monitor_common, "run", return_value=completed(stdout)):
                self.assertIsNone(monitor_common.parse_json_command(["cmd"]))


class RepoStatusTest(unittest.TestCase):
    def test_reports_ahead_and_behind_counts(self):
        with patch.object(
            monitor_common,
            "run_text",
            side_effect=["origin/master", "2\t5"],
        ):
            self.assertEqual(
                monitor_common.repo_status(),
                {"upstream": "origin/master", "ahead": 2, "behind": 5},
            )

    def test_returns_none_without_upstream_and_none_counts_when_empty(self):
        with patch.object(monitor_common, "run_text", return_value=""):
            self.assertIsNone(monitor_common.repo_status())
        with patch.object(monitor_common, "run_text", side_effect=["origin/main", ""]):
            self.assertEqual(
                monitor_common.repo_status(),
                {"upstream": "origin/main", "ahead": None, "behind": None},
            )


class VersionHelpersTest(unittest.TestCase):
    def test_extract_and_compare_versions(self):
        self.assertEqual(monitor_common.extract_version("Version: 1.13.2"), "1.13.2")
        self.assertEqual(monitor_common.extract_version("geth v1.14.11-stable"), "1.14.11-stable")
        self.assertIsNone(monitor_common.extract_version("no version here"))
        self.assertEqual(monitor_common.version_key(None), None)
        self.assertEqual(monitor_common.version_key("dev"), None)
        self.assertEqual(monitor_common.compare_versions("1.13.0", "1.13.2"), "outdated")
        self.assertEqual(monitor_common.compare_versions("1.14.0", "1.13.2"), "ahead")
        self.assertEqual(monitor_common.compare_versions("1.13.2", "1.13.2"), "current")
        self.assertEqual(monitor_common.compare_versions(None, "1.13.2"), "unknown")


class SystemctlShowTest(unittest.TestCase):
    def test_parses_properties_and_skips_malformed_lines(self):
        stdout = "LoadState=loaded\nMalformed\nExecStart=/usr/bin/cl --flag=x=y\n"
        with patch.object(monitor_common, "run", return_value=completed(stdout)):
            result = monitor_common.systemctl_show("cl", "LoadState", "ExecStart")
        self.assertEqual(
            result,
            {"LoadState": "loaded", "ExecStart": "/usr/bin/cl --flag=x=y"},
        )

    def test_no_properties_or_failed_command_returns_empty(self):
        with patch.object(monitor_common, "run") as run_mock:
            self.assertEqual(monitor_common.systemctl_show("cl"), {})
            run_mock.assert_not_called()
        with patch.object(monitor_common, "run", return_value=completed("", returncode=1)):
            self.assertEqual(monitor_common.systemctl_show("cl", "LoadState"), {})


class RunTimeoutTest(unittest.TestCase):
    def test_timeout_returns_bounded_result_instead_of_raising(self):
        expired = subprocess.TimeoutExpired(cmd=["systemctl", "show", "cl"], timeout=30)
        with patch.object(monitor_common.subprocess, "run", side_effect=expired):
            result = monitor_common.run(["systemctl", "show", "cl"])
        self.assertEqual(result.returncode, 124)
        self.assertEqual(result.stdout, "")
        self.assertIn("timed out", result.stderr)

    def test_timeout_is_passed_to_subprocess(self):
        with patch.object(monitor_common.subprocess, "run", return_value=completed("ok")) as run_mock:
            monitor_common.run(["ss", "-ltnpH"], timeout=7)
        self.assertEqual(run_mock.call_args.kwargs["timeout"], 7)

    def test_default_timeout_is_finite(self):
        self.assertGreater(monitor_common.DEFAULT_COMMAND_TIMEOUT_SECONDS, 0)

    def test_missing_command_returns_127_instead_of_raising(self):
        with patch.object(
            monitor_common.subprocess,
            "run",
            side_effect=FileNotFoundError(2, "No such file or directory", "systemctl"),
        ):
            result = monitor_common.run(["systemctl", "show", "cl"])
        self.assertEqual(result.returncode, 127)
        self.assertEqual(result.stdout, "")
        self.assertIn("not found", result.stderr)

    def test_missing_binary_does_not_break_stats_json(self):
        with patch.object(monitor_common, "run", return_value=completed("", returncode=127)):
            self.assertEqual(
                monitor_common.service_statuses(["cl"]),
                {"cl": "not_installed"},
            )


class BatchedServiceStatusTest(unittest.TestCase):
    def test_map_unit_state(self):
        m = monitor_common._map_unit_state
        self.assertEqual(m("not-found", "inactive", ""), "not_installed")
        self.assertEqual(m("loaded", "failed", "enabled"), "failed")
        self.assertEqual(m("loaded", "active", "disabled"), "running")
        self.assertEqual(m("loaded", "inactive", "enabled"), "stopped")
        self.assertEqual(m("loaded", "inactive", "static"), "stopped")
        self.assertEqual(m("loaded", "inactive", "linked"), "stopped")
        self.assertEqual(m("loaded", "inactive", "linked-runtime"), "stopped")
        self.assertEqual(m("loaded", "inactive", "disabled"), "disabled")

    def test_batched_show_parses_blocks_and_missing_units(self):
        out = (
            "Id=eth1.service\nLoadState=loaded\nActiveState=active\nUnitFileState=enabled\n\n"
            "Id=cl.service\nLoadState=loaded\nActiveState=failed\nUnitFileState=enabled\n\n"
            "Id=validator.service\nLoadState=loaded\nActiveState=inactive\nUnitFileState=disabled\n"
        )
        calls = []

        def fake_run(command, *, cwd=None):
            calls.append(command)
            return completed(out)

        with patch.object(monitor_common, "run", side_effect=fake_run):
            result = monitor_common.service_statuses(["eth1", "cl", "validator"])
        self.assertEqual(result, {"eth1": "running", "cl": "failed", "validator": "disabled"})
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][:2], ["systemctl", "show"])

    def test_empty_list_makes_no_calls(self):
        with patch.object(monitor_common, "run") as run:
            self.assertEqual(monitor_common.service_statuses([]), {})
        run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
