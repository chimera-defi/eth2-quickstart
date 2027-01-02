#!/usr/bin/env python3
import importlib.util
import io
import json
import unittest
from contextlib import redirect_stderr
from pathlib import Path
from unittest.mock import patch

ROOT_DIR = Path(__file__).resolve().parent.parent
MODULE_PATH = ROOT_DIR / "install" / "utils" / "debug_json.py"
SPEC = importlib.util.spec_from_file_location("debug_json", MODULE_PATH)
debug_json = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(debug_json)


class DebugJsonTest(unittest.TestCase):
    def test_build_payload_filters_requested_service(self):
        fake_stats = {
            "summary": {"status": "warn", "issues_detected": 2},
            "doctor_summary": {"status": "warn"},
            "repo_status": {"upstream": "origin/master", "ahead": 0, "behind": 1},
            "issues": [{"kind": "planner_state", "severity": "warn", "summary": "needs phase1"}],
            "service_states": {"cl": "running", "validator": "stopped"},
        }
        with (
            patch.object(debug_json.stats_json, "build_payload", return_value=fake_stats),
            patch.object(
                debug_json,
                "systemctl_show",
                return_value={
                    "LoadState": "loaded",
                    "UnitFileState": "enabled",
                    "ActiveState": "active",
                    "SubState": "running",
                    "FragmentPath": "/etc/systemd/system/cl.service",
                    "ExecStart": "/usr/bin/cl",
                    "ExecMainPID": "4242",
                },
            ),
            patch.object(
                debug_json, "recent_errors", return_value={"service": "cl", "count": 2, "sample": "sample error"}
            ),
            patch.object(
                debug_json,
                "listening_ports",
                return_value=[{"local_address": "127.0.0.1:5052", "peer_address": "*", "raw": "raw"}],
            ),
            patch.object(debug_json, "journal_lines", return_value=["line1", "line2"]),
        ):
            payload = debug_json.build_payload(requested_services=["cl"], log_lines=10)

        self.assertEqual(payload["summary"]["services_examined"], 1)
        self.assertEqual(payload["services"][0]["service"], "cl")
        self.assertEqual(payload["services"][0]["unit"]["main_pid"], 4242)
        self.assertEqual(payload["services"][0]["listen_sockets"][0]["local_address"], "127.0.0.1:5052")

    def test_service_debug_reuses_one_journal_fetch(self):
        unit = {
            "LoadState": "loaded",
            "UnitFileState": "enabled",
            "ActiveState": "active",
            "SubState": "running",
            "FragmentPath": "/etc/systemd/system/cl.service",
            "ExecStart": "/usr/bin/cl",
            "ExecMainPID": "4242",
        }
        lines = ["ok", "ERROR boom"]
        with (
            patch.object(debug_json, "systemctl_show", return_value=unit),
            patch.object(debug_json, "journal_lines", return_value=lines) as journal_mock,
            patch.object(
                debug_json,
                "recent_errors",
                return_value={"service": "cl", "count": 1, "sample": "ERROR boom"},
            ) as recent_mock,
            patch.object(debug_json, "listening_ports", return_value=[]),
        ):
            result = debug_json.service_debug("cl", service_state="running", log_lines=10)

        journal_mock.assert_called_once_with("cl", lines=200)
        recent_mock.assert_called_once_with("cl", lines=200, journal=lines)
        self.assertEqual(result["recent_log_tail"], lines)
        self.assertEqual(result["recent_error"]["count"], 1)

    def test_build_payload_shares_listen_socket_snapshot(self):
        fake_stats = {
            "summary": {"status": "warn", "issues_detected": 1},
            "issues": [],
            "doctor_summary": {"status": "warn"},
            "repo_status": None,
            "service_states": {"eth1": "running", "cl": "running"},
        }
        ports = [
            {
                "local_address": "127.0.0.1:8551",
                "peer_address": "0.0.0.0:*",
                "raw": 'LISTEN 0 4096 127.0.0.1:8551 0.0.0.0:* users:(("geth",pid=4242,fd=7))',
            }
        ]
        with (
            patch.object(debug_json.stats_json, "build_payload", return_value=fake_stats),
            patch.object(debug_json, "systemctl_show", return_value={"ExecMainPID": "4242"}),
            patch.object(debug_json, "journal_lines", return_value=[]),
            patch.object(debug_json, "recent_errors", return_value=None),
            patch.object(debug_json, "listening_ports", return_value=ports) as ports_mock,
        ):
            payload = debug_json.build_payload(requested_services=["eth1", "cl"], log_lines=10)

        self.assertEqual(ports_mock.call_args_list[0].kwargs, {})
        self.assertEqual(
            [call.kwargs.get("snapshot") for call in ports_mock.call_args_list[1:]],
            [ports, ports],
        )
        self.assertEqual(payload["services"][0]["listen_sockets"][0]["local_address"], "127.0.0.1:8551")

    def test_service_debug_attributes_snapshot_only_to_known_pid(self):
        ports = [{"local_address": "127.0.0.1:8551", "raw": "pid=4242,fd=7"}]
        with (
            patch.object(
                debug_json,
                "systemctl_show",
                side_effect=[
                    {"ExecMainPID": "0"},
                    {"ExecMainPID": "4242"},
                ],
            ),
            patch.object(debug_json, "journal_lines", return_value=[]),
            patch.object(debug_json, "recent_errors", return_value=None),
        ):
            stopped = debug_json.service_debug("cl", service_state="stopped", log_lines=1, ports_snapshot=ports)
            running = debug_json.service_debug("eth1", service_state="running", log_lines=1, ports_snapshot=ports)

        self.assertEqual(stopped["listen_sockets"], [])
        self.assertEqual(running["listen_sockets"], ports)

    def test_parse_args_and_validate_services(self):
        args = debug_json.parse_args(["--json", "--service", "cl", "--service", "cl", "--lines", "7"])
        self.assertTrue(args.json)
        self.assertEqual(args.lines, 7)
        self.assertEqual(debug_json._validate_services(args.service), ["cl"])
        with self.assertRaises(SystemExit) as ctx:
            debug_json._validate_services(["cl", "unknown"])
        self.assertIn("unknown", str(ctx.exception))

    def test_selected_services_prefers_installed_and_falls_back(self):
        states = {"eth1": "running", "cl": "not_installed", "validator": "stopped"}
        self.assertEqual(debug_json._selected_services([], states), ["eth1", "validator"])
        all_missing = {name: "not_installed" for name in debug_json.SERVICES}
        self.assertEqual(debug_json._selected_services([], all_missing), debug_json.SERVICES[:3])
        self.assertEqual(debug_json._selected_services(["cl"], all_missing), ["cl"])

    def test_service_debug_handles_invalid_pid_and_trims_logs(self):
        unit = {
            "LoadState": "loaded",
            "UnitFileState": "enabled",
            "ActiveState": "active",
            "SubState": "running",
            "FragmentPath": "/etc/systemd/system/cl.service",
            "ExecStart": "/usr/bin/cl",
            "ExecMainPID": "not-a-pid",
        }
        with (
            patch.object(debug_json, "systemctl_show", return_value=unit),
            patch.object(debug_json, "journal_lines", return_value=["1", "2", "3"]),
            patch.object(debug_json, "recent_errors", return_value=None),
            patch.object(debug_json, "listening_ports", return_value=[]) as ports_mock,
        ):
            result = debug_json.service_debug("cl", service_state="running", log_lines=2)

        self.assertIsNone(result["unit"]["main_pid"])
        self.assertEqual(result["recent_log_tail"], ["2", "3"])
        self.assertEqual(result["listen_sockets"], [])
        ports_mock.assert_not_called()
        with (
            patch.object(debug_json, "systemctl_show", return_value={**unit, "ExecMainPID": "0"}),
            patch.object(debug_json, "journal_lines", return_value=[]),
            patch.object(debug_json, "recent_errors", return_value=None),
            patch.object(debug_json, "listening_ports", return_value=[]) as ports_mock,
        ):
            result = debug_json.service_debug("cl", service_state="failed", log_lines=1)
        self.assertIsNone(result["unit"]["main_pid"])
        self.assertEqual(result["listen_sockets"], [])
        ports_mock.assert_not_called()

    def test_parse_args_rejects_nonpositive_and_huge_lines(self):
        for value in ("0", "-1", "-100", str(debug_json.MAX_LOG_LINES + 1), "999999999"):
            stderr = io.StringIO()
            with redirect_stderr(stderr):
                with self.assertRaises(SystemExit) as ctx:
                    debug_json.parse_args(["--lines", value])
            self.assertEqual(ctx.exception.code, 2)
            self.assertIn("--lines must be between", stderr.getvalue())

    def test_invalid_fixture_exits_with_code_two(self):
        with patch.dict("os.environ", {debug_json.FIXTURE_ENV: "{bad"}, clear=False):
            with redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as ctx:
                    debug_json.build_payload()
        self.assertEqual(ctx.exception.code, 2)
        with patch.dict("os.environ", {debug_json.FIXTURE_ENV: json.dumps([])}, clear=False):
            with redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as ctx:
                    debug_json.build_payload()
        self.assertEqual(ctx.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
