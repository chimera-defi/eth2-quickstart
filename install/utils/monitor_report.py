#!/usr/bin/env python3
"""Compact monitoring export, history, and snapshot helpers."""

from __future__ import annotations

import argparse
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Any


SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from monitor_common import now_iso, parse_fixture_json  # noqa: E402
import stats_json  # noqa: E402
import update_check  # noqa: E402


MONITOR_DIR_ENV = "ETH2QS_MONITOR_DIR"
MONITOR_STATS_FIXTURE_ENV = "ETH2QS_MONITOR_STATS_FIXTURE"
MONITOR_UPDATE_FIXTURE_ENV = "ETH2QS_MONITOR_UPDATE_FIXTURE"


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("action", nargs="?", default="export", choices=("export", "snapshot", "history"))
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--limit", type=int, default=5)
    parser.add_argument("-h", "--help", action="store_true")
    args = parser.parse_args(argv)
    if args.limit < 0:
        print("--limit must be zero or greater", file=sys.stderr)
        raise SystemExit(2)
    return args


def monitor_dir() -> Path:
    configured = os.environ.get(MONITOR_DIR_ENV)
    if configured:
        return Path(configured).expanduser().resolve()
    return (Path.home() / ".eth2qs-monitor").resolve()


def snapshots_dir() -> Path:
    return monitor_dir() / "snapshots"


def _current_stats_payload() -> dict[str, Any]:
    fixture = os.environ.get(MONITOR_STATS_FIXTURE_ENV)
    if fixture:
        return parse_fixture_json(fixture, MONITOR_STATS_FIXTURE_ENV)
    return stats_json.build_payload()


def _current_update_payload() -> dict[str, Any]:
    fixture = os.environ.get(MONITOR_UPDATE_FIXTURE_ENV)
    if fixture:
        return parse_fixture_json(fixture, MONITOR_UPDATE_FIXTURE_ENV)
    return update_check.build_payload()


def _combined_status(*statuses: str) -> str:
    values = set(statuses)
    if "fail" in values:
        return "fail"
    if "warn" in values:
        return "warn"
    if "pass" in values:
        return "pass"
    return "info"


def build_export_payload(
    *,
    stats_payload: dict[str, Any] | None = None,
    update_payload: dict[str, Any] | None = None,
) -> dict[str, Any]:
    stats_data = _current_stats_payload() if stats_payload is None else stats_payload
    update_data = _current_update_payload() if update_payload is None else update_payload
    for label, data, keys, list_key in (
        ("stats payload", stats_data, ("status", "services_failed", "issues_detected"), "issues"),
        ("update payload", update_data, ("status", "outdated_components", "repo_behind_commits"), "checks"),
    ):
        if not isinstance(data, dict):
            print(f"Invalid {label}: must be a JSON object", file=sys.stderr)
            raise SystemExit(2)
        summary = data.get("summary")
        if not isinstance(summary, dict) or any(key not in summary for key in keys):
            print(f"Invalid {label}: missing required summary fields", file=sys.stderr)
            raise SystemExit(2)
        for key in keys:
            value = summary[key]
            if key == "status":
                if not isinstance(value, str):
                    print(f"Invalid {label}: summary.status must be a string", file=sys.stderr)
                    raise SystemExit(2)
            elif key == "repo_behind_commits" and value is None:
                # update_check reports null when the checkout has no upstream or
                # git provenance cannot be determined.
                continue
            elif not isinstance(value, int) or isinstance(value, bool):
                print(f"Invalid {label}: summary.{key} must be an integer", file=sys.stderr)
                raise SystemExit(2)
        entries = data.get(list_key, [])
        required_entry_keys = {
            "issues": ("severity", "kind", "summary"),
            "checks": ("component", "status", "summary"),
        }[list_key]
        if not isinstance(entries, list) or any(
            not isinstance(entry, dict)
            or any(field not in entry for field in required_entry_keys)
            for entry in entries
        ):
            print(
                f"Invalid {label}: {list_key} must be a list of objects with "
                f"{', '.join(required_entry_keys)}",
                file=sys.stderr,
            )
            raise SystemExit(2)
    top_issues = [
        issue
        for issue in stats_data.get("issues", [])
        if issue.get("severity") in {"warn", "fail"}
    ][:5]
    update_findings = [
        check
        for check in update_data.get("checks", [])
        if check.get("status") == "warn"
    ][:5]
    summary = {
        "status": _combined_status(
            stats_data["summary"]["status"],
            update_data["summary"]["status"],
        ),
        "stats_status": stats_data["summary"]["status"],
        "update_status": update_data["summary"]["status"],
        "services_failed": stats_data["summary"]["services_failed"],
        "issues_detected": stats_data["summary"]["issues_detected"],
        "outdated_components": update_data["summary"]["outdated_components"],
        "repo_behind_commits": update_data["summary"]["repo_behind_commits"],
    }
    return {
        "generated_at": now_iso(),
        "summary": summary,
        "top_issues": top_issues,
        "update_findings": update_findings,
        "stats": {
            "summary": stats_data["summary"],
            "doctor_summary": stats_data.get("doctor_summary"),
            "repair_preview": stats_data.get("repair_preview", []),
        },
        "update_check": {
            "summary": update_data["summary"],
            "checks": update_data.get("checks", []),
        },
    }


def snapshot_filename(generated_at: str) -> str:
    safe = generated_at.replace("+00:00", "Z").replace(":", "")
    return f"{safe}.json"


def _replace_exclusive(src: Path, dest: Path) -> None:
    fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.close(fd)
    try:
        os.replace(src, dest)
    except BaseException:
        try:
            dest.unlink()
        except FileNotFoundError:
            pass
        raise


def write_snapshot() -> dict[str, Any]:
    stats_payload = _current_stats_payload()
    update_payload = _current_update_payload()
    export_payload = build_export_payload(stats_payload=stats_payload, update_payload=update_payload)
    target_dir = snapshots_dir()
    target_dir.mkdir(parents=True, exist_ok=True)
    base_name = snapshot_filename(export_payload["generated_at"])
    payload = {
        "generated_at": export_payload["generated_at"],
        "export": export_payload,
        "stats": stats_payload,
        "update_check": update_payload,
    }
    fd, tmp_name = tempfile.mkstemp(dir=str(target_dir), prefix=".snapshot-", suffix=".tmp")
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, indent=2)
            handle.flush()
            os.fsync(handle.fileno())
        stem = base_name[:-5] if base_name.endswith(".json") else base_name
        path: Path | None = None
        for attempt in range(1, 10000):
            candidate = target_dir / (base_name if attempt == 1 else f"{stem}-{attempt}.json")
            try:
                try:
                    os.link(tmp_path, candidate)
                except FileExistsError:
                    continue
                except OSError:
                    _replace_exclusive(tmp_path, candidate)
                path = candidate
                break
            except FileExistsError:
                continue
        if path is None:
            raise RuntimeError("could not allocate a unique snapshot filename")
    finally:
        try:
            tmp_path.unlink()
        except FileNotFoundError:
            pass
    return {
        "generated_at": export_payload["generated_at"],
        "summary": export_payload["summary"],
        "path": str(path),
    }


def _load_snapshot(path: Path) -> dict[str, Any] | None:
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError, UnicodeDecodeError, RecursionError):
        return None
    return payload if isinstance(payload, dict) else None


def _snapshot_summary(payload: dict[str, Any]) -> dict[str, Any] | None:
    export = payload.get("export")
    if not isinstance(export, dict):
        return None
    summary = export.get("summary")
    if not isinstance(summary, dict):
        return None
    for key in ("issues_detected", "services_failed", "outdated_components"):
        value = summary.get(key, 0)
        if not isinstance(value, int) or isinstance(value, bool):
            return None
    return summary


def _snapshot_order_key(path: Path) -> tuple[str, int, str]:
    name = path.name
    base = name
    ordinal = 1
    if name.endswith(".json"):
        stem = name[:-5]
        base_stem, sep, suffix = stem.rpartition("-")
        if sep and suffix.isdigit():
            base = base_stem + ".json"
            ordinal = int(suffix)
    return (base, ordinal, name)


def build_history_payload(limit: int = 5) -> dict[str, Any]:
    paths = sorted(snapshots_dir().glob("*.json"), key=_snapshot_order_key, reverse=True)
    entries: list[dict[str, Any]] = []
    if limit <= 0:
        paths = []
    for path in paths:
        payload = _load_snapshot(path)
        if not payload:
            continue
        summary = _snapshot_summary(payload)
        if summary is None:
            continue
        entry = {
            "generated_at": payload.get("generated_at"),
            "path": str(path),
            "summary": summary,
        }
        entries.append(entry)
        if len(entries) >= limit:
            break
    for index, entry in enumerate(entries[:-1]):
        next_summary = entries[index + 1]["summary"]
        summary = entry["summary"]
        entry["delta"] = {
            "issues_detected": summary.get("issues_detected", 0) - next_summary.get("issues_detected", 0),
            "services_failed": summary.get("services_failed", 0) - next_summary.get("services_failed", 0),
            "outdated_components": summary.get("outdated_components", 0) - next_summary.get("outdated_components", 0),
        }
    return {
        "generated_at": now_iso(),
        "summary": {
            "entries": len(entries),
            "monitor_dir": str(monitor_dir()),
        },
        "entries": entries,
    }


def print_export_human(payload: dict[str, Any]) -> None:
    summary = payload["summary"]
    print("=== Monitor Export ===")
    print(
        f"status={summary['status']} "
        f"stats={summary['stats_status']} "
        f"updates={summary['update_status']} "
        f"issues={summary['issues_detected']} "
        f"services_failed={summary['services_failed']} "
        f"outdated_components={summary['outdated_components']} "
        f"repo_behind={summary['repo_behind_commits']}"
    )
    if payload["top_issues"]:
        print("top_issues=")
        for issue in payload["top_issues"]:
            print(f"  - [{issue['severity']}] {issue['kind']}: {issue['summary']}")
    if payload["update_findings"]:
        print("update_findings=")
        for check in payload["update_findings"]:
            print(f"  - {check['component']}: {check['summary']}")


def print_history_human(payload: dict[str, Any]) -> None:
    print("=== Monitor History ===")
    print(f"entries={payload['summary']['entries']} dir={payload['summary']['monitor_dir']}")
    for entry in payload["entries"]:
        summary = entry["summary"]
        line = (
            f"- {entry['generated_at']} "
            f"status={summary.get('status')} "
            f"issues={summary.get('issues_detected')} "
            f"failed={summary.get('services_failed')} "
            f"outdated={summary.get('outdated_components')} "
            f"path={entry['path']}"
        )
        if "delta" in entry:
            delta = entry["delta"]
            line += (
                f" delta(issues={delta['issues_detected']},"
                f" failed={delta['services_failed']},"
                f" outdated={delta['outdated_components']})"
            )
        print(line)


def main() -> None:
    args = parse_args(sys.argv[1:])
    if args.help:
        print("Usage: ./install/utils/monitor.sh [export|snapshot|history] [--json] [--limit N]")
        return

    if args.action == "snapshot":
        payload = write_snapshot()
        if args.json:
            print(json.dumps(payload, indent=2))
            return
        print(f"Saved monitor snapshot: {payload['path']}")
        print(
            f"status={payload['summary']['status']} "
            f"issues={payload['summary']['issues_detected']} "
            f"failed={payload['summary']['services_failed']} "
            f"outdated={payload['summary']['outdated_components']}"
        )
        return

    if args.action == "history":
        payload = build_history_payload(limit=args.limit)
        if args.json:
            print(json.dumps(payload, indent=2))
            return
        print_history_human(payload)
        return

    payload = build_export_payload()
    if args.json:
        print(json.dumps(payload, indent=2))
        return
    print_export_human(payload)


if __name__ == "__main__":
    main()
