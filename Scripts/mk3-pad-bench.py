#!/usr/bin/env python3
"""Observe daemon input while an EP0-only worker temporarily steps pad settings."""

import argparse
import os
from pathlib import Path
import select
import signal
import socket
import subprocess
import sys
import time

from kk_daemon import CLIError, DaemonControlClient, parse_ack

SOCKET = "/var/run/kompletekontrol-maschine.sock"


def format_input(line, sequence):
    if not line.startswith(b"in @"):
        return None
    parts = line.decode("ascii").split(maxsplit=2)
    if len(parts) != 3:
        raise ValueError("Incomplete daemon input record")
    timestamp = int(parts[1][1:], 16)
    raw = bytes.fromhex(parts[2])
    if not raw or len(raw) > 64:
        raise ValueError("Unexpected daemon HID report length")
    record = (f"timestamp={timestamp} clock=daemon-monotonic-ns endpoint=0x83 interface=4 "
              f"type=interrupt seq={sequence} len={len(raw)} data={raw.hex(' ')}")
    return raw[0], record


def run(seconds, reference_only):
    if os.geteuid() != 0:
        raise ValueError("Run with sudo; the EP0 feature worker needs administrator access")
    control = DaemonControlClient(SOCKET)
    try:
        control.connect()
        status, identity = parse_ack(control._request(8)[1])
        if status != 0 or "product=0x1600 " not in identity or "firmware=1.4.6" not in identity:
            raise ValueError(f"Expected connected MK3 firmware 1.4.6: {identity}")
    finally:
        control.close()
    spy = Path(__file__).resolve().parents[1] / ".build/debug/MK2USBSpy"
    if not spy.is_file():
        raise ValueError("Build first: swift build --product MK2USBSpy")
    observer = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    child = None
    try:
        observer.connect(SOCKET)
        # The legacy text channel broadcasts real input to accepted sockets.
        # Send no registration or commands, so this never evicts a client.
        mode = "--pad-reference" if reference_only else "--pad-sequence"
        child = subprocess.Popen([str(spy), "--pid", "0x1600", mode, "--seconds", str(seconds)], stdout=subprocess.PIPE)
        worker_fd = child.stdout.fileno()
        buffers = {observer.fileno(): b"", worker_fd: b""}
        active_phase = False
        phase_reports = sequence = 0
        empty_phase = False
        deadline = time.monotonic() + seconds * (1 if reference_only else 4) + 20
        while worker_fd in buffers:
            if time.monotonic() > deadline:
                raise ValueError("Feature worker exceeded its bounded capture duration")
            readable, _, _ = select.select(list(buffers), [], [], 0.5)
            # Apply phase markers before assigning newly received input.
            for fd in sorted(readable, key=lambda item: item != worker_fd):
                data = os.read(fd, 65536)
                if not data:
                    if fd != worker_fd:
                        raise ValueError("Daemon input observer disconnected")
                    del buffers[fd]
                    break
                buffers[fd] += data
                if len(buffers[fd]) > 131072:
                    raise ValueError("Unbounded diagnostic line")
                while b"\n" in buffers[fd]:
                    line, buffers[fd] = buffers[fd].split(b"\n", 1)
                    if fd == worker_fd:
                        print(line.decode("utf-8", "replace"), flush=True)
                        if line.startswith(b"PAD_CAPTURE "):
                            active_phase = True
                            phase_reports = 0
                        elif line.startswith(b"PAD_CAPTURE_END "):
                            active_phase = False
                            if phase_reports == 0:
                                empty_phase = True
                                child.send_signal(signal.SIGINT)
                                print("No pad reports in phase; requested stop and restoration.", file=sys.stderr)
                    else:
                        sequence += 1
                        parsed = format_input(line, sequence)
                        if parsed is not None and active_phase:
                            report_id, record = parsed
                            print(record, flush=True)
                            if report_id == 2:
                                phase_reports += 1
        status = child.wait(timeout=8)
        return 1 if empty_phase else status
    finally:
        observer.close()
        if child is not None:
            if child.poll() is None:
                child.send_signal(signal.SIGINT)
                try:
                    child.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
                    print("Worker did not finish restoration; inspect saved original D0 bytes.", file=sys.stderr)
            child.stdout.close()


def main():
    parser = argparse.ArgumentParser(
        description="Capture MK3 pads through the running daemon without USB takeover; "
        "temporarily step D0 and restore its exact original bytes.",
        epilog="Example: sudo Scripts/mk3-pad-bench.py --reference-only --seconds 10\n"
        "Exit codes: 0 success; 1 runtime/empty-input failure; 2 usage error; 130 interrupted.",
    )
    parser.add_argument("--seconds", type=int, default=20, choices=range(1, 31), help="seconds per phase (default: 20)")
    parser.add_argument("--reference-only", action="store_true", help="one phase at unchanged original D0")
    args = parser.parse_args()
    try:
        return run(args.seconds, args.reference_only)
    except KeyboardInterrupt:
        print("Interrupted; original-report restoration requested.", file=sys.stderr)
        return 130
    except (CLIError, OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"Cannot complete pad bench: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
