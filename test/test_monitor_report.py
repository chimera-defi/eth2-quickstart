#!/usr/bin/env python3
import importlib.util
import json
import os
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

ROOT_DIR = Path(__file__).resolve().parent.parent
MODULE_PATH = ROOT_DIR / "install" / "utils" / "monitor_report.py"
SPEC = importlib.util.spec_from_file_location("monitor_report", MODULE_PATH)
monitor_report = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(monitor_report)


class MonitorReportTest(unittest.TestCase):
    def test_export_payload_combines_stats_and_update(self):
        payload = monitor_report.build_export_payload(
            stats_payload={
                "summary": {
                    "status": "warn",
                    "services_failed": 1,
                    "issues_detected": 3,
                },
                "issues": [
                    {"kind": "planner_state", "severity": "warn", "summary": "needs phase1"},
                    {"kind": "jwt_missing", "severity": "fail", "summary": "missing jwt"},
                ],
                "doctor_summary": {"status": "warn"},
                "repair_preview": [],
            },
            update_payload={
                "summary": {
                    "status": "warn",
                    "outdated_components": 2,
                    "repo_behind_commits": 4,
                },
                "checks": [
                    {"component": "repo", "status": "warn", "summary": "behind"},
                    {"component": "geth", "status": "warn", "summary": "outdated"},
                ],
            },
        )

        self.assertEqual(payload["summary"]["status"], "warn")
        self.assertEqual(payload["summary"]["services_failed"], 1)
        self.assertEqual(payload["summary"]["outdated_components"], 2)
        self.assertEqual(len(payload["top_issues"]), 2)
        self.assertEqual(len(payload["update_findings"]), 2)

    def test_export_accepts_unknown_repo_behind_commits(self):
        payload = monitor_report.build_export_payload(
            stats_payload={
                "summary": {
                    "status": "pass",
                    "services_failed": 0,
                    "issues_detected": 0,
                },
                "issues": [],
            },
            update_payload={
                "summary": {
                    "status": "info",
                    "outdated_components": 0,
                    "repo_behind_commits": None,
                },
                "checks": [],
            },
        )
        self.assertIsNone(payload["summary"]["repo_behind_commits"])

    def test_snapshot_filename_normalizes_utc_suffix(self):
        self.assertEqual(
            monitor_report.snapshot_filename("2026-12-15T14:11:00.123456+00:00"),
            "2026-12-15T141100.123456Z.json",
        )
        self.assertEqual(
            monitor_report.snapshot_filename("2026-12-15T14:11:00+00:00"),
            "2026-12-15T141100Z.json",
        )

    def test_history_payload_computes_deltas_and_skips_bad_files(self):
        def snapshot(generated_at, issues, failed, outdated):
            return {
                "generated_at": generated_at,
                "export": {
                    "summary": {
                        "status": "warn",
                        "issues_detected": issues,
                        "services_failed": failed,
                        "outdated_components": outdated,
                    }
                },
            }

        with tempfile.TemporaryDirectory() as tmpdir:
            snap_dir = Path(tmpdir) / "snapshots"
            snap_dir.mkdir()
            (snap_dir / "2026-12-15T100000Z.json").write_text(
                json.dumps(snapshot("2026-12-15T10:00:00+00:00", issues=1, failed=0, outdated=1)),
                encoding="utf-8",
            )
            (snap_dir / "2026-12-15T110000Z.json").write_text(
                json.dumps(snapshot("2026-12-15T11:00:00+00:00", issues=3, failed=1, outdated=2)),
                encoding="utf-8",
            )
            (snap_dir / "2026-12-15T120000Z.json").write_text(
                json.dumps(snapshot("2026-12-15T12:00:00+00:00", issues=4, failed=0, outdated=3)),
                encoding="utf-8",
            )
            (snap_dir / "2026-12-15T130000Z.json").write_text("{bad json", encoding="utf-8")
            with patch.dict(os.environ, {monitor_report.MONITOR_DIR_ENV: tmpdir}, clear=False):
                history = monitor_report.build_history_payload(limit=2)
                no_history = monitor_report.build_history_payload(limit=0)

        self.assertEqual(no_history["summary"]["entries"], 0)
        self.assertEqual(history["summary"]["entries"], 2)
        self.assertEqual(history["summary"]["monitor_dir"], str(Path(tmpdir).resolve()))
        newest, older = history["entries"]
        self.assertEqual(newest["generated_at"], "2026-12-15T12:00:00+00:00")
        self.assertNotIn("delta", older)
        self.assertEqual(
            newest["delta"],
            {"issues_detected": 1, "services_failed": -1, "outdated_components": 1},
        )

    def test_snapshot_and_history_round_trip(self):
        fake_stats = json.dumps(
            {
                "summary": {"status": "pass", "services_failed": 0, "issues_detected": 0},
                "issues": [],
                "doctor_summary": {"status": "pass"},
                "repair_preview": [],
            }
        )
        fake_update = json.dumps(
            {
                "summary": {"status": "pass", "outdated_components": 0, "repo_behind_commits": 0},
                "checks": [],
            }
        )
        with tempfile.TemporaryDirectory() as tmpdir, patch.dict(
            os.environ,
            {
                monitor_report.MONITOR_DIR_ENV: tmpdir,
                monitor_report.MONITOR_STATS_FIXTURE_ENV: fake_stats,
                monitor_report.MONITOR_UPDATE_FIXTURE_ENV: fake_update,
            },
            clear=False,
        ):
            snapshot = monitor_report.write_snapshot()
            history = monitor_report.build_history_payload(limit=5)
            snapshot_path = Path(snapshot["path"])
            snapshot_exists = snapshot_path.exists()
            snapshot_name = snapshot_path.name

        self.assertTrue(snapshot_exists)
        self.assertTrue(snapshot_name.endswith("Z.json"))
        self.assertNotIn("+0000", snapshot_name)
        self.assertEqual(history["summary"]["entries"], 1)
        self.assertEqual(history["entries"][0]["summary"]["status"], "pass")

    def test_snapshot_falls_back_to_exclusive_write_without_hardlinks(self):
        fake_stats = json.dumps(
            {
                "summary": {"status": "pass", "services_failed": 0, "issues_detected": 0},
                "issues": [],
                "doctor_summary": {"status": "pass"},
                "repair_preview": [],
            }
        )
        fake_update = json.dumps(
            {
                "summary": {"status": "pass", "outdated_components": 0, "repo_behind_commits": 0},
                "checks": [],
            }
        )
        for link_error in (
            PermissionError(1, "Operation not permitted"),
            OSError(95, "Operation not supported"),
        ):
            with self.subTest(link_error=link_error), tempfile.TemporaryDirectory() as tmpdir, patch.dict(
                os.environ,
                {
                    monitor_report.MONITOR_DIR_ENV: tmpdir,
                    monitor_report.MONITOR_STATS_FIXTURE_ENV: fake_stats,
                    monitor_report.MONITOR_UPDATE_FIXTURE_ENV: fake_update,
                },
                clear=False,
            ), patch.object(monitor_report, "now_iso", return_value="2026-12-15T12:00:00+00:00"), patch.object(
                monitor_report.os, "link", side_effect=link_error
            ):
                first = monitor_report.write_snapshot()
                second = monitor_report.write_snapshot()
                first_path = Path(first["path"])
                second_path = Path(second["path"])
                first_payload = json.loads(first_path.read_text(encoding="utf-8"))
                second_payload = json.loads(second_path.read_text(encoding="utf-8"))
                leftovers = list((Path(tmpdir) / "snapshots").glob(".snapshot-*"))
                self.assertEqual(first_path.name, "2026-12-15T120000Z.json")
                self.assertEqual(second_path.name, "2026-12-15T120000Z-2.json")
                self.assertEqual(first_payload["export"]["summary"]["status"], "pass")
                self.assertEqual(second_payload["export"]["summary"]["status"], "pass")
                self.assertEqual(leftovers, [])

    def test_snapshot_fallback_cleans_reservation_on_replace_failure(self):
        fake_stats = json.dumps(
            {
                "summary": {"status": "pass", "services_failed": 0, "issues_detected": 0},
                "issues": [],
                "doctor_summary": {"status": "pass"},
                "repair_preview": [],
            }
        )
        fake_update = json.dumps(
            {
                "summary": {"status": "pass", "outdated_components": 0, "repo_behind_commits": 0},
                "checks": [],
            }
        )
        with tempfile.TemporaryDirectory() as tmpdir, patch.dict(
            os.environ,
            {
                monitor_report.MONITOR_DIR_ENV: tmpdir,
                monitor_report.MONITOR_STATS_FIXTURE_ENV: fake_stats,
                monitor_report.MONITOR_UPDATE_FIXTURE_ENV: fake_update,
            },
            clear=False,
        ), patch.object(monitor_report, "now_iso", return_value="2026-12-15T12:00:00+00:00"), patch.object(
            monitor_report.os, "link", side_effect=OSError(95, "Operation not supported")
        ), patch.object(monitor_report.os, "replace", side_effect=OSError(5, "Input/output error")):
            snap_dir = Path(tmpdir) / "snapshots"
            with self.assertRaises(OSError):
                monitor_report.write_snapshot()
            leftovers = list(snap_dir.iterdir()) if snap_dir.exists() else []
        self.assertEqual(leftovers, [])

    def test_history_skips_corrupt_and_malformed_snapshots(self):
        good = {
            "generated_at": "2026-12-15T12:00:00+00:00",
            "export": {
                "summary": {"status": "pass", "issues_detected": 1, "services_failed": 0, "outdated_components": 0}
            },
        }
        bad_payloads = {
            "binary.json": b"\xff\xfe",
            "array.json": b"[]",
            "export_list.json": json.dumps({"export": []}).encode(),
            "summary_null.json": json.dumps({"export": {"summary": None}}).encode(),
            "bad_count.json": json.dumps(
                {"export": {"summary": {"issues_detected": "3", "services_failed": 0, "outdated_components": 0}}}
            ).encode(),
            "bool_count.json": json.dumps(
                {"export": {"summary": {"issues_detected": True, "services_failed": 0, "outdated_components": 0}}}
            ).encode(),
            "no_summary.json": json.dumps({"export": {}}).encode(),
        }
        with tempfile.TemporaryDirectory() as tmpdir:
            snap_dir = Path(tmpdir) / "snapshots"
            snap_dir.mkdir()
            (snap_dir / "good.json").write_text(json.dumps(good), encoding="utf-8")
            for name, data in bad_payloads.items():
                (snap_dir / name).write_bytes(data)
            with patch.dict(os.environ, {monitor_report.MONITOR_DIR_ENV: tmpdir}, clear=False):
                history = monitor_report.build_history_payload(limit=10)
        self.assertEqual(history["summary"]["entries"], 1)
        self.assertEqual(history["entries"][0]["summary"]["issues_detected"], 1)

    def test_concurrent_snapshots_are_unique_while_writing(self):
        fake_stats = json.dumps(
            {
                "summary": {"status": "pass", "services_failed": 0, "issues_detected": 0},
                "issues": [],
                "doctor_summary": {"status": "pass"},
                "repair_preview": [],
            }
        )
        fake_update = json.dumps(
            {
                "summary": {"status": "pass", "outdated_components": 0, "repo_behind_commits": 0},
                "checks": [],
            }
        )
        with tempfile.TemporaryDirectory() as tmpdir, patch.dict(
            os.environ,
            {
                monitor_report.MONITOR_DIR_ENV: tmpdir,
                monitor_report.MONITOR_STATS_FIXTURE_ENV: fake_stats,
                monitor_report.MONITOR_UPDATE_FIXTURE_ENV: fake_update,
            },
            clear=False,
        ), patch.object(monitor_report, "now_iso", return_value="2026-12-15T12:00:00+00:00"):
            with ThreadPoolExecutor(max_workers=6) as pool:
                results = list(pool.map(lambda _: monitor_report.write_snapshot(), range(6)))
            paths = [Path(item["path"]) for item in results]
            unique_count = len({str(path) for path in paths})
            all_exist = all(path.exists() for path in paths)
            leftovers = list((Path(tmpdir) / "snapshots").glob(".snapshot-*"))
            history = monitor_report.build_history_payload(limit=10)

        self.assertEqual(unique_count, 6)
        self.assertTrue(all_exist)
        self.assertEqual(leftovers, [])
        self.assertEqual(history["summary"]["entries"], 6)

    def test_history_orders_collision_suffix_snapshots_newest_first(self):
        fake_update = json.dumps(
            {
                "summary": {"status": "pass", "outdated_components": 0, "repo_behind_commits": 0},
                "checks": [],
            }
        )

        def fake_stats(issues):
            return json.dumps(
                {
                    "summary": {"status": "warn", "services_failed": 0, "issues_detected": issues},
                    "issues": [{"kind": "x", "severity": "warn", "summary": "s"}],
                }
            )

        with tempfile.TemporaryDirectory() as tmpdir, patch.object(
            monitor_report, "now_iso", return_value="2026-12-15T12:00:00+00:00"
        ):
            env = {
                monitor_report.MONITOR_DIR_ENV: tmpdir,
                monitor_report.MONITOR_UPDATE_FIXTURE_ENV: fake_update,
            }
            for issues in (1, 2, 3):
                env[monitor_report.MONITOR_STATS_FIXTURE_ENV] = fake_stats(issues)
                with patch.dict(os.environ, env, clear=False):
                    monitor_report.write_snapshot()
            with patch.dict(os.environ, env, clear=False):
                history = monitor_report.build_history_payload(limit=10)

        names = [Path(entry["path"]).name for entry in history["entries"]]
        self.assertEqual(
            names,
            [
                "2026-12-15T120000Z-3.json",
                "2026-12-15T120000Z-2.json",
                "2026-12-15T120000Z.json",
            ],
        )
        self.assertEqual(history["entries"][0]["summary"]["issues_detected"], 3)
        self.assertEqual(history["entries"][0]["delta"]["issues_detected"], 1)
        self.assertEqual(history["entries"][1]["delta"]["issues_detected"], 1)
        self.assertNotIn("delta", history["entries"][2])

    def test_malformed_fixtures_and_payloads_exit_cleanly(self):
        valid_stats = json.dumps(
            {
                "summary": {"status": "pass", "services_failed": 0, "issues_detected": 0},
                "issues": [],
            }
        )
        valid_update = json.dumps(
            {
                "summary": {"status": "pass", "outdated_components": 0, "repo_behind_commits": 0},
                "checks": [],
            }
        )
        for env_name, bad_value, other_env, other_value in (
            (monitor_report.MONITOR_STATS_FIXTURE_ENV, "{bad", monitor_report.MONITOR_UPDATE_FIXTURE_ENV, valid_update),
            (monitor_report.MONITOR_UPDATE_FIXTURE_ENV, "{bad", monitor_report.MONITOR_STATS_FIXTURE_ENV, valid_stats),
        ):
            with patch.dict(os.environ, {env_name: bad_value, other_env: other_value}, clear=False):
                with self.assertRaises(SystemExit) as ctx:
                    monitor_report.build_export_payload()
            self.assertEqual(ctx.exception.code, 2)
        with patch.dict(
            os.environ,
            {
                monitor_report.MONITOR_STATS_FIXTURE_ENV: "[]",
                monitor_report.MONITOR_UPDATE_FIXTURE_ENV: "{}",
            },
            clear=False,
        ):
            with self.assertRaises(SystemExit) as ctx:
                monitor_report.build_export_payload()
        self.assertEqual(ctx.exception.code, 2)
        with patch.dict(
            os.environ,
            {
                monitor_report.MONITOR_STATS_FIXTURE_ENV: valid_stats,
                monitor_report.MONITOR_UPDATE_FIXTURE_ENV: valid_update,
            },
            clear=False,
        ):
            for kwargs in (
                {"stats_payload": {}},
                {"update_payload": {}},
            ):
                with self.assertRaises(SystemExit) as ctx:
                    monitor_report.build_export_payload(**kwargs)
                self.assertEqual(ctx.exception.code, 2)
        malformed_cases = (
            (
                {"summary": {"status": "pass", "services_failed": 0, "issues_detected": 0}, "issues": [None]},
                json.loads(valid_update),
            ),
            (
                json.loads(valid_stats),
                {"summary": {"status": "pass", "outdated_components": 0, "repo_behind_commits": 0}, "checks": [None]},
            ),
            (
                {"summary": {"status": "pass", "services_failed": "1", "issues_detected": 0}, "issues": []},
                json.loads(valid_update),
            ),
            (
                json.loads(valid_stats),
                {"summary": {"status": "pass", "outdated_components": 0, "repo_behind_commits": "2"}, "checks": []},
            ),
        )
        for stats_payload, update_payload in malformed_cases:
            with self.assertRaises(SystemExit) as ctx:
                monitor_report.build_export_payload(
                    stats_payload=stats_payload,
                    update_payload=update_payload,
                )
            self.assertEqual(ctx.exception.code, 2)
        with self.assertRaises(SystemExit) as ctx:
            monitor_report.build_export_payload(
                stats_payload={"summary": {"status": "pass"}},
                update_payload={
                    "summary": {"status": "pass", "outdated_components": 0, "repo_behind_commits": 0},
                    "checks": [],
                },
            )
        self.assertEqual(ctx.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
