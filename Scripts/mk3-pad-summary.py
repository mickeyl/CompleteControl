#!/usr/bin/env python3
"""Summarize raw MK3 probe records, without reconstructing semantic pad notes."""

import argparse
from contextlib import nullcontext
import gzip
import json
from pathlib import Path
import re
import statistics
import sys


def open_capture(path):
    return gzip.open(path, "rt", encoding="utf-8") if path.suffix == ".gz" else path.open(encoding="utf-8")


def distribution(values):
    if not values:
        return {"count": 0, "minimum": None, "median": None, "maximum": None}
    return {
        "count": len(values),
        "minimum": min(values),
        "median": statistics.median(values),
        "maximum": max(values),
    }


def summarize(path, physical_pad, lines=None):
    index = (3 - (physical_pad - 1) // 4) * 4 + (physical_pad - 1) % 4
    samples = {0: [], 1: [], 4: []}
    release_records = 0
    reports = 0
    sensitivity = None
    phase = 1
    with (open_capture(path) if lines is None else nullcontext(lines)) as capture:
        for line in capture:
            if line.startswith("PAD_CAPTURE "):
                match = re.search(r"sensitivity=(\d+)", line)
                if match is None:
                    raise ValueError(f"{path}: invalid PAD_CAPTURE metadata")
                sensitivity = int(match.group(1))
                phase_match = re.search(r"phase=(\d+)", line)
                phase = int(phase_match.group(1)) if phase_match else 1
            if "endpoint=0x83 interface=4" not in line or " data=" not in line:
                continue
            raw = bytes.fromhex(line.split(" data=", 1)[1])
            if not raw or raw[0] != 2:
                continue
            if len(raw) != 64:
                raise ValueError(f"{path}: expected a 64-byte pad report, got {len(raw)}")
            reports += 1
            for offset in range(1, 62, 3):
                pad = raw[offset]
                word = int.from_bytes(raw[offset + 1 : offset + 3], "big")
                if pad == 0 and word == 0:
                    break
                if pad != index:
                    continue
                kind, value = word >> 12, word & 0xFFF
                if kind in samples:
                    samples[kind].append(value)
                elif kind in (2, 3):
                    release_records += 1
    if sensitivity is None:
        raise ValueError(f"{path}: missing PAD_CAPTURE metadata")
    return {
        "path": str(path),
        "physical_pad": physical_pad,
        "phase": phase,
        "sensitivity": sensitivity,
        "pad_reports": reports,
        "raw_touch_records": distribution(samples[0]),
        "raw_strike_records": distribution(samples[1]),
        "raw_pressure_records": distribution(samples[4]),
        "raw_release_record_count": release_records,
    }


def summarize_all(path, physical_pad):
    results = []
    phase_lines = None
    with open_capture(path) as capture:
        for line in capture:
            if line.startswith("PAD_CAPTURE "):
                if phase_lines is not None:
                    results.append(summarize(path, physical_pad, phase_lines))
                phase_lines = [line]
            elif line.startswith("PAD_CAPTURE_END "):
                if phase_lines is not None:
                    results.append(summarize(path, physical_pad, phase_lines))
                    phase_lines = None
            elif phase_lines is not None:
                phase_lines.append(line)
    if phase_lines is not None:
        results.append(summarize(path, physical_pad, phase_lines))
    if not results:
        raise ValueError(f"{path}: missing PAD_CAPTURE metadata")
    return results


def main():
    parser = argparse.ArgumentParser(
        description="Compare raw pad records from bounded MK3 sensitivity captures. "
        "Record counts are not semantic note counts or force-normalized measurements.",
        epilog="Example: Scripts/mk3-pad-summary.py /tmp/cc-mk3-pads-*.txt --json\n"
        "Exit codes: 0 success; 1 capture/read error; 2 usage error.",
    )
    parser.add_argument("captures", nargs="+", type=Path)
    parser.add_argument("--pad", type=int, default=1, choices=range(1, 17), help="physical pad number (default: 1)")
    parser.add_argument("--json", action="store_true", help="emit one JSON array")
    args = parser.parse_args()
    try:
        results = [result for path in args.captures for result in summarize_all(path, args.pad)]
    except (OSError, ValueError) as error:
        print(f"Cannot summarize capture: {error}", file=sys.stderr)
        return 1
    if args.json:
        print(json.dumps(results))
    else:
        print("Phase  Sensitivity  Pad reports  Strike records  Min / median / max  Touch records  File")
        for result in results:
            strikes = result["raw_strike_records"]
            print(f"{result['phase']:>5}  {result['sensitivity']:>11}  {result['pad_reports']:>11}  {strikes['count']:>14}  "
                  f"{strikes['minimum']} / {strikes['median']} / {strikes['maximum']}  "
                  f"{result['raw_touch_records']['count']:>13}  {result['path']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
