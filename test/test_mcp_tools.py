#!/usr/bin/env python3
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from mcp_server import eth2qs_mcp_tools as tools


class McpToolsTest(unittest.TestCase):
    def test_tool_names_contain_expected_contract(self):
        self.assertIn("eth2qs_info", tools.TOOL_NAMES)
        self.assertIn("eth2qs_doctor_json", tools.TOOL_NAMES)
        self.assertIn("eth2qs_ensure_apply", tools.TOOL_NAMES)
        self.assertIn("eth2qs_client_options", tools.TOOL_NAMES)
        self.assertIn("eth2qs_stats_json", tools.TOOL_NAMES)
        self.assertIn("eth2qs_update_check_json", tools.TOOL_NAMES)
        self.assertIn("eth2qs_debug_json", tools.TOOL_NAMES)
        self.assertIn("eth2qs_monitor_export_json", tools.TOOL_NAMES)
        self.assertIn("eth2qs_monitor_history_json", tools.TOOL_NAMES)
        self.assertIn("eth2qs_phase1", tools.TOOL_NAMES)
        self.assertIn("eth2qs_phase2", tools.TOOL_NAMES)
        self.assertIn("eth2qs_cleanup_host_dry_run", tools.TOOL_NAMES)
        self.assertIn("eth2qs_repair_preview", tools.TOOL_NAMES)
        self.assertIn("eth2qs_repair_apply", tools.TOOL_NAMES)

    def test_server_info_includes_groups_and_examples(self):
        info = tools.server_info()
        self.assertIn("tool_groups", info)
        self.assertIn("call_examples", info)
        self.assertIn("eth2qs_phase2", info["tool_groups"]["mutating_confirm_required"])
        self.assertIn("eth2qs_client_options", info["tool_groups"]["read_only"])
        self.assertIn("eth2qs_stats_json", info["tool_groups"]["read_only"])
        self.assertIn("eth2qs_update_check_json", info["tool_groups"]["read_only"])
        self.assertIn("eth2qs_debug_json", info["tool_groups"]["read_only"])
        self.assertIn("eth2qs_monitor_export_json", info["tool_groups"]["read_only"])
        self.assertIn("eth2qs_repair_preview", info["tool_groups"]["read_only"])
        self.assertIn("eth2qs_repair_apply", info["tool_groups"]["mutating_confirm_required"])
        self.assertEqual(info["call_examples"]["eth2qs_phase1"]["confirmation_token"], "apply")

    def test_client_options_lists_valid_choices(self):
        options = tools.client_options()
        self.assertIn("geth", options["execution_clients"])
        self.assertIn("prysm", options["consensus_clients"])
        self.assertIn("mev-boost", options["mev_options"])
        self.assertEqual(options["ethgas_requires"]["mev"], "commit-boost")

    def test_wrapper_client_options_json_matches_mcp(self):
        wrapper = Path(tools.ROOT_DIR) / "scripts" / "eth2qs.sh"
        completed = subprocess.run(
            [str(wrapper), "client-options", "--json"],
            cwd=str(tools.ROOT_DIR),
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(completed.returncode, 0, msg=completed.stderr)
        payload = json.loads(completed.stdout)
        self.assertEqual(payload, tools.client_options())

    def test_confirm_gate_blocks_mutations(self):
        with self.assertRaises(ValueError):
            tools.ensure_apply(confirm=False, confirmation_token="")
        with self.assertRaises(ValueError):
            tools.phase1(confirm=False, confirmation_token="")
        with self.assertRaises(ValueError):
            tools.phase2(confirm=False, confirmation_token="")
        with self.assertRaises(ValueError):
            tools.repair_apply(confirm=False, confirmation_token="")
        with self.assertRaises(ValueError):
            tools.stop(confirm=True, confirmation_token="wrong")

    def test_logs_rejects_out_of_range_lines(self):
        with self.assertRaises(ValueError):
            tools.logs(lines=0)
        with self.assertRaises(ValueError):
            tools.logs(lines=501)
        with self.assertRaises(ValueError):
            tools.debug_json(lines=0)
        with self.assertRaises(ValueError):
            tools.monitor_history_json(limit=0)

    def test_chain_is_passed_as_two_argv_tokens_accepted_by_wrapper(self):
        # ensure.sh and plan.sh only accept "--chain VALUE" (two tokens);
        # "--chain=VALUE" is rejected as an unknown option.
        self.assertEqual(tools._validate_chain("ethereum"), ["--chain", "ethereum"])
        self.assertEqual(tools._validate_chain(None), [])
        wrapper = Path(tools.ROOT_DIR) / "scripts" / "eth2qs.sh"
        completed = subprocess.run(
            [str(wrapper), "plan", "--json", "--chain", "monad"],
            cwd=str(tools.ROOT_DIR),
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertNotIn("Unknown option", completed.stderr)
        self.assertEqual(json.loads(completed.stdout)["chain"], "monad")

    def test_debug_rejects_unknown_service(self):
        with self.assertRaises(ValueError):
            tools.debug_json(service="unknown")

    def test_phase2_rejects_unknown_client_values(self):
        with self.assertRaises(ValueError):
            tools.phase2(execution="unknown", confirm=True, confirmation_token="apply")
        with self.assertRaises(ValueError):
            tools.phase2(consensus="unknown", confirm=True, confirmation_token="apply")
        with self.assertRaises(ValueError):
            tools.phase2(mev="unknown", confirm=True, confirmation_token="apply")

    def test_doctor_json_dispatches_to_wrapper(self):
        fake = {
            "command": ["/repo/scripts/eth2qs.sh", "doctor", "--json"],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "{}",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            result = tools.doctor_json()
        self.assertEqual(result["stdout"], "{}")
        run_mock.assert_called_once()

    def test_stats_json_dispatches_to_wrapper(self):
        fake = {
            "command": ["/repo/scripts/eth2qs.sh", "stats", "--json"],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "{}",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            result = tools.stats_json()
        self.assertEqual(result["stdout"], "{}")
        run_mock.assert_called_once()

    def test_update_check_json_dispatches_to_wrapper(self):
        fake = {
            "command": ["/repo/scripts/eth2qs.sh", "update-check", "--json"],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "{}",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            result = tools.update_check_json()
        self.assertEqual(result["stdout"], "{}")
        run_mock.assert_called_once()

    def test_debug_json_dispatches_to_wrapper(self):
        fake = {
            "command": ["/repo/scripts/eth2qs.sh", "debug", "--json", "--service", "cl", "--lines", "40"],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "{}",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            result = tools.debug_json(service="cl", lines=40)
        self.assertEqual(result["stdout"], "{}")
        run_mock.assert_called_once()

    def test_monitor_export_json_dispatches_to_wrapper(self):
        fake = {
            "command": ["/repo/scripts/eth2qs.sh", "monitor", "export", "--json"],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "{}",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            result = tools.monitor_export_json()
        self.assertEqual(result["stdout"], "{}")
        run_mock.assert_called_once()

    def test_monitor_history_json_dispatches_to_wrapper(self):
        fake = {
            "command": ["/repo/scripts/eth2qs.sh", "monitor", "history", "--json", "--limit", "5"],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "{}",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            result = tools.monitor_history_json(limit=5)
        self.assertEqual(result["stdout"], "{}")
        run_mock.assert_called_once()

    def test_repair_preview_dispatches_to_wrapper(self):
        fake = {
            "command": ["/repo/scripts/eth2qs.sh", "repair"],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "preview",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            result = tools.repair_preview()
        self.assertEqual(result["stdout"], "preview")
        run_mock.assert_called_once()

    def test_repair_apply_dispatches_to_wrapper(self):
        fake = {
            "command": ["/repo/scripts/eth2qs.sh", "repair", "--apply", "--confirm"],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "applied",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            result = tools.repair_apply(confirm=True, confirmation_token="apply")
        self.assertEqual(result["stdout"], "applied")
        run_mock.assert_called_once()

    def test_phase2_maps_client_flags(self):
        fake = {
            "command": [],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            tools.phase2(
                execution="geth",
                consensus="prysm",
                mev="mev-boost",
                ethgas=False,
                confirm=True,
                confirmation_token="apply",
            )
        called = run_mock.call_args[0][0]
        self.assertIn("phase2", called)
        self.assertIn("--execution=geth", called)
        self.assertIn("--consensus=prysm", called)
        self.assertIn("--mev=mev-boost", called)

    def test_validators_list_maps_filters_and_rejects_bad_type(self):
        fake = {
            "command": [],
            "cwd": "/repo",
            "exit_code": 0,
            "stdout": "{}",
            "stderr": "",
            "ok": True,
        }
        with patch("mcp_server.eth2qs_mcp_tools._run", return_value=fake) as run_mock:
            tools.validators_list(min_balance=32, max_balance=2048, withdrawal_type="0X02", status="active")
        called = run_mock.call_args[0][0]
        self.assertEqual(
            called[1:],
            [
                "validators",
                "--json",
                "--min-balance",
                "32.0",
                "--max-balance",
                "2048.0",
                "--withdrawal-type",
                "0x02",
                "--status",
                "active",
            ],
        )
        with self.assertRaises(ValueError):
            tools.validators_list(withdrawal_type="0x99")

    def test_validator_op_preview_lists_safe_cli_commands(self):
        for operation, expected in tools.VALIDATOR_OPS.items():
            preview = tools.validator_op_preview(operation=operation)
            self.assertTrue(preview["preview"])
            self.assertFalse(preview["executed"])
            self.assertEqual(preview["cli_command"], f"./scripts/eth2qs.sh {expected}")
        with self.assertRaises(ValueError):
            tools.validator_op_preview(operation="bogus")

    def test_public_exports_cover_validator_tools(self):
        self.assertIn("validators_list", tools.__all__)
        self.assertIn("validator_op_preview", tools.__all__)

    def test_repo_root_env_override_is_honored(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            repo = Path(tmpdir)
            with patch.dict("os.environ", {"REPO_ROOT": str(repo)}, clear=False):
                self.assertEqual(tools.resolve_repo_root(), repo.resolve())


if __name__ == "__main__":
    unittest.main()
