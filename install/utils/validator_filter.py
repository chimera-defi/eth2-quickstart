#!/usr/bin/env python3
"""Filter a beacon-node validators payload by balance, withdrawal type, status.

Reads a JSON object {"data": [ <validator entry>, ... ]} from a file argument
(or stdin if "-"), applies the filters, and writes the same shape to stdout.

Withdrawal type matches the prefix of validator.withdrawal_credentials:
  0x00 = BLS, 0x01 = execution address, 0x02 = compounding (EIP-7251).
Balances are compared in ETH (entry "balance" is gwei).

Used by validator_list.sh and covered by install/test/test_validator_filter.sh.
"""
import argparse
import json
import math
import sys


def keep(v, min_b, max_b, wtype, status):
    if not isinstance(v, dict):
        return False
    raw_balance = v.get("balance", 0)
    if isinstance(raw_balance, bool):
        return False
    try:
        bal = int(raw_balance) / 1e9
    except (TypeError, ValueError, OverflowError):
        return False
    if min_b is not None and bal < min_b:
        return False
    if max_b is not None and bal > max_b:
        return False
    if wtype:
        validator = v.get("validator")
        if not isinstance(validator, dict):
            validator = {}
        cred = str(validator.get("withdrawal_credentials", "") or "").lower()
        if not cred.startswith(wtype):
            return False
    if status and status not in str(v.get("status", "") or "").lower():
        return False
    return True


def main():
    p = argparse.ArgumentParser()
    p.add_argument("path", help="input JSON file, or - for stdin")
    p.add_argument("--min-balance", type=float, default=None)
    p.add_argument("--max-balance", type=float, default=None)
    p.add_argument("--withdrawal-type", default=None)
    p.add_argument("--status", default=None)
    args = p.parse_args()

    wtype = args.withdrawal_type.lower() if args.withdrawal_type else None
    if wtype and wtype not in ("0x00", "0x01", "0x02"):
        print("withdrawal-type must be 0x00, 0x01, or 0x02", file=sys.stderr)
        return 2
    for flag, value in (("--min-balance", args.min_balance), ("--max-balance", args.max_balance)):
        if value is not None and not math.isfinite(value):
            print(f"{flag} must be a finite number", file=sys.stderr)
            return 2
    status = args.status.lower() if args.status else None

    try:
        if args.path == "-":
            raw = json.load(sys.stdin)
        else:
            with open(args.path, encoding="utf-8") as f:
                raw = json.load(f)
    except OSError as exc:
        print(f"validator_filter: cannot read {args.path}: {exc}", file=sys.stderr)
        return 2
    except (ValueError, UnicodeDecodeError, RecursionError) as exc:
        print(f"validator_filter: invalid JSON input: {exc}", file=sys.stderr)
        return 2

    if not isinstance(raw, dict):
        print("validator_filter: input must be a JSON object with a 'data' list", file=sys.stderr)
        return 2
    data = raw.get("data", [])
    if not isinstance(data, list):
        print("validator_filter: input 'data' must be a list", file=sys.stderr)
        return 2

    raw["data"] = [
        v for v in data
        if keep(v, args.min_balance, args.max_balance, wtype, status)
    ]
    try:
        json.dump(raw, sys.stdout)
    except RecursionError:
        print("validator_filter: input is nested too deeply to serialize", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
