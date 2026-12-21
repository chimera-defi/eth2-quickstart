#!/usr/bin/env python3
"""Structured debug surface for eth2-quickstart services."""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path
from typing import Any


SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from monitor_common import (  # noqa: E402
    SERVICES,
    configure_stdio,
    journal_lines,
    listening_ports,
    now_iso,
    parse_fixture_json,
    recent_errors,
    systemctl_show,
    write_json,
)
import stats_json  # noqa: E402


FIXTURE_ENV = "ETH2QS_DEBUG_FIXTURE"
DEFAULT_LOG_LINES = 40
MAX_LOG_LINES = 10000
UNIT_PROPERTIES = (
    "LoadState",
    "UnitFileState",
    "ActiveState",
    "SubState",
    "FragmentPath",
    "ExecStart",
    "ExecMainPID",
)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--service", action="append", default=[])
    parser.add_argument("--lines", type=int, default=DEFAULT_LOG_LINES)
    parser.add_argument("-h", "--help", action="store_true")
    args = parser.parse_args(argv)
    if args.lines < 1 or args.lines > MAX_LOG_LINES:
        print(f"--lines must be between 1 and {MAX_LOG_LINES}", file=sys.stderr)
        raise SystemExit(2)
    return args


def _validate_services(requested: list[str]) -> list[str]:
    if not requested:
        return []
    unknown = sorted({service for service in requested if service not in SERVICES})
    if unknown:
        raise SystemExit(f"Unsupported service(s): {', '.join(unknown)}")
    deduped: list[str] = []
    for service in requested:
        if service not in deduped:
            deduped.append(service)
    return deduped


def _selected_services(requested: list[str], service_states: dict[str, str]) -> list[str]:
    validated = _validate_services(requested)
    if validated:
        return validated
    installed = [service for service, state in service_states.items() if state != "not_installed"]
    return installed or list(SERVICES[:3])


def _safe_pid(value: str) -> int | None:
    try:
        pid = int(value)
    except (TypeError, ValueError):
        return None
    return pid if pid > 0 else None


def service_debug(
    service: str,
    *,
    service_state: str,
    log_lines: int,
    ports_snapshot: list[dict[str, str]] | None = None,
) -> dict[str, Any]:
    unit = systemctl_show(service, *UNIT_PROPERTIES)
    pid = _safe_pid(unit.get("ExecMainPID", ""))
    journal_max = max(log_lines, 200)
    logs = journal_lines(service, lines=journal_max)
    if pid is None:
        sockets = []
    elif ports_snapshot is None:
        sockets = listening_ports(pid=pid)
    else:
        sockets = listening_ports(pid=pid, snapshot=ports_snapshot)
    return {
        "service": service,
        "status": service_state,
        "unit": {
            "load_state": unit.get("LoadState"),
            "unit_file_state": unit.get("UnitFileState"),
            "active_state": unit.get("ActiveState"),
            "sub_state": unit.get("SubState"),
            "fragment_path": unit.get("FragmentPath"),
            "exec_start": unit.get("ExecStart"),
            "main_pid": pid,
        },
        "recent_error": recent_errors(service, lines=journal_max, journal=logs),
        "listen_sockets": sockets,
        "recent_log_tail": logs[-log_lines:],
    }


def build_payload(*, requested_services: list[str] | None = None, log_lines: int = DEFAULT_LOG_LINES) -> dict[str, Any]:
    fixture = os.environ.get(FIXTURE_ENV)
    if fixture:
        return parse_fixture_json(fixture, FIXTURE_ENV)

    requested = requested_services or []
    validated_requested = _validate_services(requested)
    stats_payload = stats_json.build_payload(service_names=validated_requested or None)
    services = _selected_services(validated_requested, stats_payload["service_states"])
    ports_snapshot = listening_ports() if services else []
    debug_services = [
        service_debug(
            service,
            service_state=stats_payload["service_states"][service],
            log_lines=log_lines,
            ports_snapshot=ports_snapshot,
        )
        for service in services
    ]
    failing_services = sum(1 for item in debug_services if item["status"] == "failed")
    stopped_services = sum(1 for item in debug_services if item["status"] == "stopped")
    return {
        "generated_at": now_iso(),
        "summary": {
            "status": stats_payload["summary"]["status"],
            "services_examined": len(debug_services),
            "services_failed": failing_services,
            "services_stopped": stopped_services,
            "issues_detected": stats_payload["summary"]["issues_detected"],
        },
        "doctor_summary": stats_payload.get("doctor_summary"),
        "repo_status": stats_payload.get("repo_status"),
        "issues": stats_payload["issues"],
        "services": debug_services,
    }


def _validate_human_payload(payload: dict[str, Any]) -> None:
    def invalid(message: str) -> None:
        print(f"Invalid debug payload: {message}", file=sys.stderr)
        raise SystemExit(2)

    if not isinstance(payload, dict):
        invalid("payload must be a JSON object")
    summary = payload.get("summary")
    if not isinstance(summary, dict):
        invalid("summary must be an object")
    for key in (
        "status",
        "services_examined",
        "services_failed",
        "services_stopped",
        "issues_detected",
    ):
        if key not in summary:
            invalid(f"summary.{key} is required")
    services = payload.get("services")
    if not isinstance(services, list):
        invalid("services must be a list")
    for item in services:
        if not isinstance(item, dict):
            invalid("services entries must be objects")
        unit = item.get("unit")
        if not isinstance(unit, dict):
            invalid("service.unit must be an object")
        for key in (
            "active_state",
            "sub_state",
            "unit_file_state",
            "fragment_path",
            "exec_start",
        ):
            if key not in unit:
                invalid(f"service.unit.{key} is required")
        for key in ("service", "status", "recent_error", "listen_sockets", "recent_log_tail"):
            if key not in item:
                invalid(f"service.{key} is required")
        recent_error = item["recent_error"]
        if recent_error is not None and (
            not isinstance(recent_error, dict)
            or "count" not in recent_error
            or "sample" not in recent_error
        ):
            invalid("service.recent_error must be null or an object with count and sample")
        sockets = item["listen_sockets"]
        if not isinstance(sockets, list) or any(
            not isinstance(sock, dict)
            or "local_address" not in sock
            or "peer_address" not in sock
            for sock in sockets
        ):
            invalid("service.listen_sockets must be a list of address objects")
        if not isinstance(item["recent_log_tail"], list):
            invalid("service.recent_log_tail must be a list")


def print_human(payload: dict[str, Any]) -> None:
    _validate_human_payload(payload)
    summary = payload["summary"]
    print("=== Debug Summary ===")
    print(f"Status: {summary['status']}")
    print(
        "Services examined: "
        f"{summary['services_examined']} "
        f"(failed={summary['services_failed']}, stopped={summary['services_stopped']})"
    )
    print(f"Issues detected: {summary['issues_detected']}")
    print("")
    for item in payload["services"]:
        unit = item["unit"]
        print(f"=== {item['service']} ===")
        print(
            f"state={item['status']} "
            f"active={unit['active_state']} "
            f"sub={unit['sub_state']} "
            f"unit_file={unit['unit_file_state']}"
        )
        print(f"fragment={unit['fragment_path'] or 'n/a'}")
        print(f"exec={unit['exec_start'] or 'n/a'}")
        if item["recent_error"]:
            print(
                f"recent_error={item['recent_error']['count']} "
                f"sample={item['recent_error']['sample']}"
            )
        else:
            print("recent_error=none")
        if item["listen_sockets"]:
            print("listen_sockets=")
            for socket in item["listen_sockets"][:5]:
                print(f"  - {socket['local_address']} -> {socket['peer_address']}")
        if item["recent_log_tail"]:
            print("recent_log_tail=")
            for line in item["recent_log_tail"][-5:]:
                print(f"  - {line}")
        print("")


def main() -> None:
    configure_stdio()
    args = parse_args(sys.argv[1:])
    if args.help:
        print("Usage: ./install/utils/debug.sh [--json] [--service <name>] [--lines <n>]")
        return
    payload = build_payload(requested_services=args.service, log_lines=args.lines)
    if args.json:
        write_json(payload)
        return
    print_human(payload)


if __name__ == "__main__":
    main()
