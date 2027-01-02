#!/usr/bin/env python3
import http.client
import importlib.util
import io
import json
import os
import unittest
from contextlib import redirect_stderr
from pathlib import Path
from unittest.mock import patch

ROOT_DIR = Path(__file__).resolve().parent.parent
MODULE_PATH = ROOT_DIR / "install" / "utils" / "update_check.py"
SPEC = importlib.util.spec_from_file_location("update_check", MODULE_PATH)
update_check = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(update_check)


class UpdateCheckTest(unittest.TestCase):
    def test_component_checks_flag_outdated_versions(self):
        with (
            patch.object(update_check, "current_geth_version", return_value=("Version: 1.13.0", "1.13.0")),
            patch.object(update_check, "current_mev_boost_version", return_value=("mev-boost 1.8.0", "1.8.0")),
            patch.object(update_check, "current_prysm_version", return_value=("Prysm 5.0.0", "5.0.0")),
            patch.object(
                update_check,
                "latest_release_tag",
                side_effect=lambda repo: {
                    "ethereum/go-ethereum": "v1.13.2",
                    "flashbots/mev-boost": "v1.8.0",
                    "prysmaticlabs/prysm": "v5.0.1",
                }.get(repo),
            ),
        ):
            checks = update_check.component_checks()

        relations = {item["component"]: item["relation"] for item in checks}
        self.assertEqual(relations["geth"], "outdated")
        self.assertEqual(relations["mev_boost"], "current")
        self.assertEqual(relations["prysm"], "outdated")

    def test_latest_release_tag_fixture_never_falls_back_to_network(self):
        fixtures = json.dumps({"ethereum/go-ethereum": "v1.13.2", "bad": 42})
        with patch.dict(os.environ, {update_check.RELEASE_FIXTURES_ENV: fixtures}, clear=False), patch.object(
            update_check, "urlopen", side_effect=AssertionError("network access attempted")
        ):
            self.assertEqual(update_check.latest_release_tag("ethereum/go-ethereum"), "v1.13.2")
            self.assertIsNone(update_check.latest_release_tag("prysmaticlabs/prysm"))
            self.assertIsNone(update_check.latest_release_tag("bad"))

    def test_latest_release_tag_invalid_fixture_returns_none_without_network(self):
        for bad_fixture in ("{invalid", '["v1.0.0"]'):
            with patch.dict(os.environ, {update_check.RELEASE_FIXTURES_ENV: bad_fixture}, clear=False), patch.object(
                update_check, "urlopen", side_effect=AssertionError("network access attempted")
            ):
                self.assertIsNone(update_check.latest_release_tag("ethereum/go-ethereum"))

    def test_component_checks_status_for_missing_current_ahead_and_unknown(self):
        cases = {
            "geth": (("not_installed", None), "v1.13.2", "info", "not installed"),
            "mev_boost": (("mev-boost 1.8.0", "1.8.0"), "v1.8.0", "pass", "matches"),
            "prysm": (("Prysm 5.1.0", "5.1.0"), "v5.0.1", "info", "newer"),
        }
        with (
            patch.object(update_check, "current_geth_version", return_value=cases["geth"][0]),
            patch.object(update_check, "current_mev_boost_version", return_value=cases["mev_boost"][0]),
            patch.object(update_check, "current_prysm_version", return_value=cases["prysm"][0]),
            patch.object(
                update_check,
                "latest_release_tag",
                side_effect=lambda repo: {
                    "ethereum/go-ethereum": "v1.13.2",
                    "flashbots/mev-boost": "v1.8.0",
                    "prysmaticlabs/prysm": "v5.0.1",
                }.get(repo),
            ),
        ):
            checks = {item["component"]: item for item in update_check.component_checks()}
        self.assertEqual((checks["geth"]["status"], checks["geth"]["relation"]), ("info", "unknown"))
        self.assertEqual((checks["mev_boost"]["status"], checks["mev_boost"]["relation"]), ("pass", "current"))
        self.assertEqual((checks["prysm"]["status"], checks["prysm"]["relation"]), ("info", "ahead"))

    def test_build_payload_includes_repo_behind_warning(self):
        fake_checks = [
            {
                "component": "geth",
                "repo": "ethereum/go-ethereum",
                "current_raw": "Version: 1.13.0",
                "current_version": "1.13.0",
                "latest_tag": "v1.13.2",
                "latest_version": "1.13.2",
                "relation": "outdated",
                "status": "warn",
                "summary": "geth is behind the latest known release",
            }
        ]
        with (
            patch.object(update_check, "component_checks", return_value=fake_checks),
            patch.object(
                update_check, "repo_status", return_value={"upstream": "origin/master", "ahead": 0, "behind": 3}
            ),
        ):
            payload = update_check.build_payload()

        self.assertEqual(payload["summary"]["status"], "warn")
        self.assertEqual(payload["summary"]["outdated_components"], 1)
        self.assertEqual(payload["summary"]["repo_behind_commits"], 3)
        self.assertEqual(payload["checks"][0]["component"], "repo")

    def test_latest_release_tag_handles_non_object_and_invalid_utf8_responses(self):
        class Response:
            def __init__(self, body):
                self.body = body

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

            def read(self):
                return self.body

        with patch.object(update_check, "urlopen", return_value=Response(b"[]")) as mocked:
            self.assertIsNone(update_check.latest_release_tag("ethereum/go-ethereum"))
        self.assertEqual(mocked.call_count, 1)

        with patch.object(update_check, "time") as time_mock, patch.object(
            update_check, "urlopen", return_value=Response(b"\xff\xfe")
        ) as mocked:
            self.assertIsNone(update_check.latest_release_tag("ethereum/go-ethereum"))
        self.assertEqual(mocked.call_count, 2)
        time_mock.sleep.assert_called_once_with(0.25)

    def test_latest_release_tag_retries_transient_network_error(self):
        class Response:
            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

            def read(self):
                return b'{"tag_name": "v1.13.2"}'

        with patch.object(update_check, "time") as time_mock, patch.object(
            update_check, "urlopen", side_effect=[TimeoutError("slow"), Response()]
        ) as mocked:
            self.assertEqual(update_check.latest_release_tag("ethereum/go-ethereum"), "v1.13.2")
        self.assertEqual(mocked.call_count, 2)
        time_mock.sleep.assert_called_once_with(0.25)

        with patch.object(update_check, "time") as time_mock, patch.object(
            update_check, "urlopen", side_effect=[TimeoutError("slow"), TimeoutError("still slow")]
        ):
            self.assertIsNone(update_check.latest_release_tag("ethereum/go-ethereum"))
        time_mock.sleep.assert_called_once_with(0.25)

        with patch.object(update_check, "time") as time_mock, patch.object(
            update_check, "urlopen", side_effect=[http.client.IncompleteRead(b""), Response()]
        ) as mocked:
            self.assertEqual(update_check.latest_release_tag("ethereum/go-ethereum"), "v1.13.2")
        self.assertEqual(mocked.call_count, 2)
        time_mock.sleep.assert_called_once_with(0.25)

    def test_latest_release_tag_fixture_object_with_non_string_tag_returns_none(self):
        fixtures = json.dumps({"ethereum/go-ethereum": ["v1.13.2"]})
        with patch.dict(os.environ, {update_check.RELEASE_FIXTURES_ENV: fixtures}, clear=False):
            self.assertIsNone(update_check.latest_release_tag("ethereum/go-ethereum"))

    def test_malformed_fixture_exits_with_code_two(self):
        for raw in ("{bad", "[]"):
            with patch.dict(os.environ, {update_check.FIXTURE_ENV: raw}, clear=False):
                with redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit) as ctx:
                        update_check.build_payload()
            self.assertEqual(ctx.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
