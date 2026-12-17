#!/usr/bin/env python3
"""Machine-readable update freshness checks for repo and installed components."""

from __future__ import annotations

import http.client
import json
import os
import sys
import time
from pathlib import Path
from typing import Any
from urllib.error import URLError
from urllib.request import Request, urlopen


SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from monitor_common import (  # noqa: E402
    COMPONENT_REPOS,
    configure_stdio,
    compare_versions,
    current_geth_version,
    current_mev_boost_version,
    current_prysm_version,
    extract_version,
    now_iso,
    parse_fixture_json,
    repo_status,
    write_json,
)


FIXTURE_ENV = "ETH2QS_UPDATE_CHECK_FIXTURE"
RELEASE_FIXTURES_ENV = "ETH2QS_RELEASE_FIXTURES"


def latest_release_tag(repo: str) -> str | None:
    fixtures = os.environ.get(RELEASE_FIXTURES_ENV)
    if fixtures:
        try:
            payload = json.loads(fixtures)
        except (ValueError, RecursionError):
            return None
        if not isinstance(payload, dict):
            return None
        tag = payload.get(repo)
        return tag if isinstance(tag, str) else None

    request = Request(
        f"https://api.github.com/repos/{repo}/releases/latest",
        headers={"Accept": "application/vnd.github+json"},
    )
    for attempt in range(2):
        try:
            with urlopen(request, timeout=8) as response:
                raw = response.read().decode("utf-8")
            payload = json.loads(raw)
        except (
            OSError,
            URLError,
            TimeoutError,
            ValueError,
            UnicodeDecodeError,
            RecursionError,
            http.client.HTTPException,
        ):
            if attempt == 0:
                time.sleep(0.25)
                continue
            return None
        if not isinstance(payload, dict):
            return None
        tag = payload.get("tag_name")
        return tag if isinstance(tag, str) else None
    return None


def component_checks() -> list[dict[str, Any]]:
    getters = {
        "geth": current_geth_version,
        "mev_boost": current_mev_boost_version,
        "prysm": current_prysm_version,
    }
    checks: list[dict[str, Any]] = []
    for name, getter in getters.items():
        raw_current, current_version = getter()
        latest_tag = latest_release_tag(COMPONENT_REPOS[name])
        latest_version = extract_version(latest_tag or "")
        relation = compare_versions(current_version, latest_version)
        if raw_current == "not_installed":
            status = "info"
            summary = f"{name} is not installed"
        elif relation == "outdated":
            status = "warn"
            summary = f"{name} is behind the latest known release"
        elif relation == "current":
            status = "pass"
            summary = f"{name} matches the latest known release"
        elif relation == "ahead":
            status = "info"
            summary = f"{name} appears newer than the latest fetched release tag"
        else:
            status = "info"
            summary = f"{name} version could not be compared to an upstream release"

        checks.append(
            {
                "component": name,
                "repo": COMPONENT_REPOS[name],
                "current_raw": raw_current,
                "current_version": current_version,
                "latest_tag": latest_tag,
                "latest_version": latest_version,
                "relation": relation,
                "status": status,
                "summary": summary,
            }
        )
    return checks


def build_payload() -> dict[str, Any]:
    fixture = os.environ.get(FIXTURE_ENV)
    if fixture:
        return parse_fixture_json(fixture, FIXTURE_ENV)

    repo = repo_status()
    checks = component_checks()
    if repo and isinstance(repo.get("behind"), int) and repo["behind"] > 0:
        checks.insert(
            0,
            {
                "component": "repo",
                "repo": str(repo["upstream"]),
                "current_raw": None,
                "current_version": None,
                "latest_tag": None,
                "latest_version": None,
                "relation": "behind",
                "status": "warn",
                "summary": f"Local checkout is behind {repo['upstream']} by {repo['behind']} commit(s)",
            },
        )

    statuses = {check["status"] for check in checks}
    if "warn" in statuses:
        status = "warn"
    elif "pass" in statuses:
        status = "pass"
    else:
        status = "info"

    return {
        "generated_at": now_iso(),
        "summary": {
            "status": status,
            "checks_total": len(checks),
            "outdated_components": sum(1 for check in checks if check["relation"] == "outdated"),
            "repo_behind_commits": repo.get("behind") if repo else None,
        },
        "repo_status": repo,
        "checks": checks,
    }


def _validate_human_payload(payload: dict[str, Any]) -> None:
    def invalid(message: str) -> None:
        print(f"Invalid update check payload: {message}", file=sys.stderr)
        raise SystemExit(2)

    if not isinstance(payload, dict):
        invalid("payload must be a JSON object")
    summary = payload.get("summary")
    if not isinstance(summary, dict):
        invalid("summary must be an object")
    for key in ("status", "checks_total", "outdated_components", "repo_behind_commits"):
        if key not in summary:
            invalid(f"summary.{key} is required")
    checks = payload.get("checks")
    required = ("component", "summary", "current_version", "current_raw", "latest_version", "latest_tag")
    if not isinstance(checks, list) or any(
        not isinstance(check, dict) or any(field not in check for field in required)
        for check in checks
    ):
        invalid(f"checks must be a list of objects with {', '.join(required)}")


def print_human(payload: dict[str, Any]) -> None:
    _validate_human_payload(payload)
    print(f"Status: {payload['summary']['status']}")
    print(
        "Summary: "
        f"checks={payload['summary']['checks_total']} "
        f"outdated={payload['summary']['outdated_components']} "
        f"repo_behind={payload['summary']['repo_behind_commits']}"
    )
    for check in payload["checks"]:
        current = check["current_version"] or check["current_raw"] or "n/a"
        latest = check["latest_version"] or check["latest_tag"] or "n/a"
        print(f"- {check['component']}: {check['summary']} (current={current}, latest={latest})")


def main() -> None:
    configure_stdio()
    args = sys.argv[1:]
    if any(arg in {"-h", "--help"} for arg in args):
        print("Usage: ./install/utils/update_check.sh [--json]")
        print("  --json    Output machine-readable update freshness data")
        return
    json_output = False
    for arg in args:
        if arg == "--json":
            json_output = True
        else:
            print(f"Unknown option: {arg}", file=sys.stderr)
            print("Usage: ./install/utils/update_check.sh [--json]", file=sys.stderr)
            raise SystemExit(2)
    payload = build_payload()
    if json_output:
        write_json(payload)
        return
    print_human(payload)


if __name__ == "__main__":
    main()
