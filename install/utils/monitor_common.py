#!/usr/bin/env python3
"""Shared helpers for eth2-quickstart monitoring, debug, and update surfaces."""

from __future__ import annotations

import json
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


SCRIPT_DIR = Path(__file__).resolve().parent
ROOT_DIR = SCRIPT_DIR.parents[1]
SERVICES = [
    "eth1",
    "cl",
    "validator",
    "mev",
    "commit-boost-pbs",
    "commit-boost-signer",
    "ethgas",
    "nginx",
    "caddy",
]
CORE_SERVICES = {"eth1", "cl", "validator"}
COMPONENT_REPOS = {
    "geth": "ethereum/go-ethereum",
    "mev_boost": "flashbots/mev-boost",
    "prysm": "prysmaticlabs/prysm",
}
READ_ONLY_COMMAND = "./scripts/eth2qs.sh doctor --json"


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def parse_fixture_json(raw: str, env_name: str) -> dict[str, Any]:
    try:
        payload = json.loads(raw)
    except (ValueError, TypeError, RecursionError) as exc:
        print(f"{env_name} must contain valid JSON: {exc}", file=sys.stderr)
        raise SystemExit(2) from None
    if not isinstance(payload, dict):
        print(f"{env_name} must contain a JSON object", file=sys.stderr)
        raise SystemExit(2)
    return payload


def configure_stdio() -> None:
    for stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if reconfigure is None:
            continue
        try:
            reconfigure(errors="backslashreplace")
        except (OSError, ValueError):
            pass


def write_json(payload: Any, handle: Any = None, *, indent: int | None = 2) -> None:
    if handle is None:
        handle = sys.stdout
    try:
        text = json.dumps(payload, indent=indent)
    except RecursionError:
        print("JSON payload is nested too deeply to serialize", file=sys.stderr)
        raise SystemExit(2) from None
    handle.write(text)
    handle.write("\n")


DEFAULT_COMMAND_TIMEOUT_SECONDS = 30


def run(
    command: list[str],
    *,
    cwd: Path | None = None,
    timeout: float = DEFAULT_COMMAND_TIMEOUT_SECONDS,
) -> subprocess.CompletedProcess[str]:
    # Every probe (systemctl, journalctl, ss, client --version) must be bounded:
    # a wedged unit, binary, or journal can otherwise block doctor/stats forever.
    try:
        return subprocess.run(
            command,
            cwd=str(cwd or ROOT_DIR),
            text=True,
            capture_output=True,
            check=False,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(
            command,
            returncode=124,
            stdout="",
            stderr=f"command timed out after {timeout}s: {' '.join(command)}",
        )
    except FileNotFoundError:
        return subprocess.CompletedProcess(
            command,
            returncode=127,
            stdout="",
            stderr=f"command not found: {command[0] if command else ''}",
        )
    except PermissionError:
        return subprocess.CompletedProcess(
            command,
            returncode=126,
            stdout="",
            stderr=f"command not executable: {command[0] if command else ''}",
        )
    except OSError as exc:
        return subprocess.CompletedProcess(
            command,
            returncode=1,
            stdout="",
            stderr=str(exc),
        )


def run_text(command: list[str], *, cwd: Path | None = None) -> str:
    return run(command, cwd=cwd).stdout.strip()


def parse_json_command(command: list[str], *, cwd: Path | None = None) -> dict[str, Any] | None:
    completed = run(command, cwd=cwd)
    if not completed.stdout.strip():
        return None
    try:
        payload = json.loads(completed.stdout)
    except (ValueError, RecursionError):
        return None
    return payload if isinstance(payload, dict) else None


def _service_status_single(service: str) -> str:
    units = run(
        ["systemctl", "list-unit-files", f"{service}.service", "--no-legend", "--plain"]
    )
    if units.returncode != 0 or f"{service}.service" not in units.stdout:
        return "not_installed"
    if run(["systemctl", "is-failed", "--quiet", service]).returncode == 0:
        return "failed"
    if run(["systemctl", "is-active", "--quiet", service]).returncode == 0:
        return "running"
    if run(["systemctl", "is-enabled", "--quiet", service]).returncode == 0:
        return "stopped"
    return "disabled"


def _map_unit_state(load_state: str, active_state: str, unit_file_state: str) -> str:
    if load_state == "not-found":
        return "not_installed"
    if active_state == "failed":
        return "failed"
    if active_state in {"active", "reloading", "refreshing"}:
        return "running"
    if unit_file_state in {
        "enabled",
        "enabled-runtime",
        "linked",
        "linked-runtime",
        "alias",
        "static",
        "indirect",
        "generated",
        "transient",
    }:
        return "stopped"
    return "disabled"


def service_statuses(services: list[str]) -> dict[str, str]:
    if not services:
        return {}
    completed = run(
        [
            "systemctl",
            "show",
            *services,
            "--property=Id,LoadState,ActiveState,UnitFileState",
        ]
    )
    if completed.returncode != 0 or not completed.stdout.strip():
        return {service: _service_status_single(service) for service in services}
    blocks: dict[str, dict[str, str]] = {}
    current: dict[str, str] = {}
    for line in completed.stdout.splitlines():
        if not line.strip():
            if current.get("Id"):
                blocks[re.sub(r"\.service$", "", current["Id"])] = current
            current = {}
            continue
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        current[key] = value
    if current.get("Id"):
        blocks[re.sub(r"\.service$", "", current["Id"])] = current
    if not blocks:
        return {service: _service_status_single(service) for service in services}
    results: dict[str, str] = {}
    for service in services:
        block = blocks.get(service)
        if block is None:
            results[service] = _service_status_single(service)
        else:
            results[service] = _map_unit_state(
                block.get("LoadState", ""),
                block.get("ActiveState", ""),
                block.get("UnitFileState", ""),
            )
    return results


def systemctl_show(service: str, *properties: str) -> dict[str, str]:
    if not properties:
        return {}
    completed = run(["systemctl", "show", service, *[f"--property={prop}" for prop in properties]])
    if completed.returncode != 0:
        return {}
    output: dict[str, str] = {}
    for line in completed.stdout.splitlines():
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        output[key] = value
    return output


def journal_lines(service: str, *, lines: int = 50) -> list[str]:
    completed = run(["journalctl", "-u", service, "-n", str(lines), "--no-pager"])
    if completed.returncode != 0:
        return []
    return [line.rstrip() for line in completed.stdout.splitlines() if line.strip()]


def recent_errors(
    service: str,
    *,
    lines: int = 200,
    journal: list[str] | None = None,
) -> dict[str, object] | None:
    if journal is None:
        journal = journal_lines(service, lines=lines)
    matches = [line for line in journal if "error" in line.lower()]
    if not matches:
        return None
    return {"service": service, "count": len(matches), "sample": matches[-1]}


def duty_lines() -> list[str]:
    completed = run(["journalctl", "-u", "validator", "-n", "1000", "--no-pager"])
    if completed.returncode != 0:
        return []
    lines = [line.strip() for line in completed.stdout.splitlines() if "timeTillDuty" in line]
    return lines[-5:]


def repo_status() -> dict[str, object] | None:
    upstream = run_text(["git", "rev-parse", "--abbrev-ref", "@{upstream}"], cwd=ROOT_DIR)
    if not upstream:
        return None
    counts = run_text(["git", "rev-list", "--left-right", "--count", f"HEAD...{upstream}"], cwd=ROOT_DIR)
    if not counts:
        return {"upstream": upstream, "ahead": None, "behind": None}
    ahead, behind = counts.split()
    return {"upstream": upstream, "ahead": int(ahead), "behind": int(behind)}


def find_prysm_binary(component: str) -> Path | None:
    prysm_dist = Path.home() / "prysm" / "dist"
    if not prysm_dist.is_dir():
        return None
    candidates = sorted(
        path
        for path in prysm_dist.iterdir()
        if component in path.name and path.is_file() and path.stat().st_mode & 0o111
    )
    return candidates[-1] if candidates else None


def version_or_unavailable(command: list[str], *, default: str = "unavailable") -> str:
    completed = run(command)
    return completed.stdout.strip() or default if completed.returncode == 0 else default


def current_geth_version() -> tuple[str, str | None]:
    completed = run(["bash", "-lc", "command -v geth >/dev/null 2>&1 && geth version"])
    stdout = completed.stdout.strip()
    if completed.returncode != 0 or not stdout:
        return "not_installed", None
    return stdout, extract_version(stdout)


def current_mev_boost_version() -> tuple[str, str | None]:
    binary = Path.home() / "mev-boost" / "mev-boost"
    if not binary.exists():
        return "not_installed", None
    stdout = run_text([str(binary), "-version"])
    return stdout or "unknown", extract_version(stdout)


def current_prysm_version() -> tuple[str, str | None]:
    binary = find_prysm_binary("validator") or find_prysm_binary("beacon-chain")
    if not binary:
        return "not_installed", None
    stdout = run_text([str(binary), "--version"])
    return stdout or "unknown", extract_version(stdout)


def get_versions() -> dict[str, str]:
    mev_boost, _ = current_mev_boost_version()
    geth, _ = current_geth_version()
    versions = {
        "mev_boost": mev_boost,
        "prysm_beacon": "not_installed",
        "prysm_validator": "not_installed",
        "geth": geth,
    }
    beacon = find_prysm_binary("beacon-chain")
    if beacon:
        versions["prysm_beacon"] = version_or_unavailable([str(beacon), "--version"])
    elif (Path.home() / "prysm" / "prysm.sh").exists():
        versions["prysm_beacon"] = "unavailable (bootstrap script present, local binary not downloaded)"
    validator = find_prysm_binary("validator")
    if validator:
        versions["prysm_validator"] = version_or_unavailable([str(validator), "--version"])
    elif (Path.home() / "prysm" / "prysm.sh").exists():
        versions["prysm_validator"] = "unavailable (bootstrap script present, local binary not downloaded)"
    return versions


def extract_version(text: str) -> str | None:
    patterns = (
        r"Version:\s*([0-9A-Za-z._+-]+)",
        r"\bv?(\d+\.\d+\.\d+(?:[-+][0-9A-Za-z._-]+)?)\b",
    )
    for pattern in patterns:
        match = re.search(pattern, text)
        if match:
            return match.group(1).lstrip("v")
    return None


def version_key(version: str | None) -> tuple[int, ...] | None:
    if not version:
        return None
    digits = re.findall(r"\d+", version)
    if not digits:
        return None
    return tuple(int(part) for part in digits[:4])


def compare_versions(current: str | None, latest: str | None) -> str:
    current_key = version_key(current)
    latest_key = version_key(latest)
    if not current_key or not latest_key:
        return "unknown"
    if current_key < latest_key:
        return "outdated"
    if current_key > latest_key:
        return "ahead"
    return "current"


def _parse_listening_ports(stdout: str) -> list[dict[str, str]]:
    results: list[dict[str, str]] = []
    for line in stdout.splitlines():
        parts = line.split()
        if len(parts) < 5:
            continue
        results.append(
            {
                "local_address": parts[3],
                "peer_address": parts[4],
                "raw": line.strip(),
            }
        )
    return results


def listening_ports(
    pid: int | None = None,
    *,
    snapshot: list[dict[str, str]] | None = None,
) -> list[dict[str, str]]:
    if snapshot is None:
        completed = run(["ss", "-ltnpH"])
        if completed.returncode != 0:
            return []
        results = _parse_listening_ports(completed.stdout)
    else:
        results = snapshot
    if not pid:
        return list(results)
    pid_fragment = f"pid={pid},"
    return [item for item in results if pid_fragment in item.get("raw", "")]
