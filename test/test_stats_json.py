#!/usr/bin/env python3
import importlib.util
import io
import json
import os
import unittest
from contextlib import redirect_stderr
from pathlib import Path
from unittest.mock import patch

ROOT_DIR = Path(__file__).resolve().parent.parent
MODULE_PATH = ROOT_DIR / "install" / "utils" / "stats_json.py"
SPEC = importlib.util.spec_from_file_location("stats_json", MODULE_PATH)
stats_json = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(stats_json)


class StatsJsonClassificationTest(unittest.TestCase):
    def classify(self, *, service_states=None, error_summary=None, doctor=None, plan=None, repo=None):
        return stats_json.classify_issues(
            service_states or {},
            error_summary or [],
            doctor,
            plan,
            repo,
        )

    def test_validator_wallet_missing_is_flagged(self):
        issues, preview = self.classify(
            error_summary=[
                {
                    "service": "validator",
                    "count": 5,
                    "sample": 'error="Wallet is not ready: no wallet found"',
                }
            ]
        )
        self.assertTrue(any(issue["kind"] == "validator_wallet_missing" for issue in issues))
        self.assertTrue(any(item["service"] == "validator" for item in preview))

    def test_config_argument_and_parse_errors_are_flagged(self):
        issues, _ = self.classify(
            error_summary=[
                {
                    "service": "commit-boost-pbs",
                    "count": 7,
                    "sample": "error: unexpected argument '--config' found",
                },
                {
                    "service": "ethgas",
                    "count": 4,
                    "sample": "TOML parse error at line 4, column 1",
                },
            ]
        )
        kinds = {issue["kind"] for issue in issues}
        self.assertIn("service_flag_mismatch", kinds)
        self.assertIn("config_parse_error", kinds)

    def test_peer_and_mev_issues_get_targeted_restart_candidates(self):
        issues, preview = self.classify(
            service_states={"cl": "running", "commit-boost-pbs": "running"},
            error_summary=[
                {
                    "service": "cl",
                    "count": 3,
                    "sample": "Failed to find and dial peers",
                },
                {
                    "service": "cl",
                    "count": 2,
                    "sample": "connect: connection refused 127.0.0.1:18550",
                },
            ],
        )
        kinds = {issue["kind"] for issue in issues}
        commands = {item["command"] for item in preview}
        self.assertIn("peer_connectivity_degraded", kinds)
        self.assertIn("mev_endpoint_unreachable", kinds)
        self.assertIn("sudo systemctl restart cl", commands)
        self.assertIn("sudo systemctl restart commit-boost-pbs", commands)

    def test_planner_and_doctor_context_become_issues(self):
        issues, preview = self.classify(
            service_states={"eth1": "not_installed"},
            doctor={"summary": {"status": "warn"}},
            plan={"state": "needs_phase1", "next_action": "phase1"},
        )
        kinds = {issue["kind"] for issue in issues}
        self.assertIn("planner_state", kinds)
        self.assertIn("doctor_summary", kinds)
        self.assertIn("core_service_missing", kinds)
        self.assertTrue(any(item["command"] == "./scripts/eth2qs.sh phase1" for item in preview))

    def test_planner_warning_prevents_false_pass(self):
        issues, _ = self.classify(plan={"state": "needs_phase2", "next_action": "phase2"})
        self.assertTrue(any(issue["kind"] == "planner_state" and issue["severity"] == "warn" for issue in issues))
        self.assertEqual(stats_json.overall_status(issues), "warn")

    def test_remaining_error_samples_and_non_core_threshold(self):
        issues, preview = self.classify(
            error_summary=[
                {
                    "service": "eth1",
                    "count": 1,
                    "sample": "listen tcp 127.0.0.1:8545: address already in use",
                },
                {
                    "service": "cl",
                    "count": 2,
                    "sample": "peer database: resource temporarily unavailable",
                },
                {
                    "service": "nginx",
                    "count": 3,
                    "sample": "upstream returned HTTP 502",
                },
                {"service": "cl", "count": 1, "sample": "minor warning"},
            ]
        )
        kinds = {issue["kind"] for issue in issues}
        self.assertIn("port_conflict", kinds)
        self.assertIn("db_lock_or_dual_process", kinds)
        recent = next(issue for issue in issues if issue["kind"] == "recent_errors_detected")
        self.assertEqual(recent["severity"], "info")
        self.assertEqual(recent["service"], "nginx")
        self.assertTrue(any(item["action"] == "port_conflict" and item["safe"] for item in preview))
        self.assertEqual(len([i for i in issues if i["kind"] == "recent_errors_detected"]), 1)

    def test_doctor_jwt_repo_updates_and_disabled_core_service(self):
        issues, preview = self.classify(
            service_states={"cl": "disabled", "validator": "stopped"},
            doctor={
                "summary": {"status": "fail"},
                "checks": [
                    {"name": "Disk", "details": "ok"},
                    {"name": "JWT secret: missing", "details": "file not found"},
                ],
            },
            plan={"state": "installed"},
            repo={"upstream": "origin/master", "ahead": 0, "behind": 4},
        )
        kinds = {issue["kind"] for issue in issues}
        self.assertIn("restart_service", kinds)
        self.assertIn("core_service_disabled", kinds)
        self.assertIn("doctor_summary", kinds)
        self.assertIn("jwt_missing", kinds)
        self.assertIn("repo_updates_available", kinds)
        disabled = next(issue for issue in issues if issue["kind"] == "core_service_disabled")
        self.assertEqual(disabled["severity"], "warn")
        repo_issue = next(issue for issue in issues if issue["kind"] == "repo_updates_available")
        self.assertIn("origin/master", repo_issue["summary"])
        self.assertTrue(
            any(item["command"] == "./scripts/eth2qs.sh update-all --git-only --backup" for item in preview)
        )

    def test_planner_follow_up_actions(self):
        self.assertEqual(
            stats_json.planner_follow_up({"next_action": "monad_install"})[0],
            "./scripts/eth2qs.sh monad-install",
        )
        self.assertEqual(stats_json.planner_follow_up({"next_action": "relogin"})[0], None)
        self.assertEqual(
            stats_json.planner_follow_up({"next_action": "review"}),
            ("./scripts/eth2qs.sh doctor --json", "Review doctor/stats/logs before making changes"),
        )
        self.assertEqual(stats_json.planner_follow_up({"next_action": "unknown"}), (None, None))
        self.assertEqual(stats_json.planner_follow_up(None), (None, None))

    def test_build_payload_aggregates_service_states_and_issues(self):
        with (
            patch.object(
                stats_json,
                "service_statuses",
                side_effect=lambda names: {
                    n: {"eth1": "running", "cl": "failed", "validator": "stopped"}[n] for n in names
                },
            ),
            patch.object(
                stats_json,
                "recent_errors",
                side_effect=lambda name: None if name == "eth1" else {"service": name, "count": 3, "sample": "error"},
            ),
            patch.object(stats_json, "get_versions", return_value={"geth": "1.0"}),
            patch.object(
                stats_json,
                "parse_json_command",
                side_effect=[{"summary": {"status": "warn"}}, {"state": "installed", "next_action": ""}],
            ),
            patch.object(
                stats_json, "repo_status", return_value={"upstream": "origin/master", "ahead": 0, "behind": 0}
            ),
            patch.object(stats_json, "duty_lines", return_value=[]),
        ):
            payload = stats_json.build_payload(service_names=["eth1", "cl", "validator"])

        self.assertEqual(payload["summary"]["services_total"], 3)
        self.assertEqual(payload["summary"]["services_running"], 1)
        self.assertEqual(payload["summary"]["services_failed"], 1)
        self.assertEqual(payload["summary"]["services_stopped"], 1)
        self.assertEqual(payload["summary"]["status"], "fail")
        self.assertEqual(payload["doctor_summary"], {"status": "warn"})
        self.assertEqual(len(payload["recent_errors"]), 2)

    def test_build_payload_returns_fixture_verbatim(self):
        fixture = {"summary": {"status": "pass"}, "custom": True}
        with patch.dict(os.environ, {stats_json.FIXTURE_ENV: json.dumps(fixture)}, clear=False):
            self.assertEqual(stats_json.build_payload(), fixture)

    def test_overall_status_respects_fail_and_warn(self):
        self.assertEqual(stats_json.overall_status([{"severity": "info"}]), "pass")
        self.assertEqual(stats_json.overall_status([{"severity": "warn"}]), "warn")
        self.assertEqual(stats_json.overall_status([{"severity": "fail"}]), "fail")

    def test_classify_issues_tolerates_malformed_error_items(self):
        issues, _ = stats_json.classify_issues(
            {},
            [
                None,
                "not-a-dict",
                {},
                {"service": "cl", "count": "not-a-number", "sample": None},
                {"service": "cl", "count": float("inf"), "sample": "x"},
                {"service": "cl", "count": None, "sample": "dial peers"},
            ],
            {"summary": "oops", "checks": [None, "bad", {}]},
            "not-a-plan",
            "not-a-repo",
        )
        kinds = {issue["kind"] for issue in issues}
        self.assertIn("peer_connectivity_degraded", kinds)

    def test_malformed_fixture_exits_with_code_two(self):
        for raw in ("{bad", "[]"):
            with patch.dict(os.environ, {stats_json.FIXTURE_ENV: raw}, clear=False):
                with redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit) as ctx:
                        stats_json.build_payload()
            self.assertEqual(ctx.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
