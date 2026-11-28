#!/bin/sh
# EP0-only diagnostics: leave the running hardware daemon and its USB claims alone.
set -eu
usage() {
    cat <<'EOF'
Usage: sudo Scripts/mk3-settings-capture.sh [--test | --pad-sequence]

Read MASCHINE MK3 F8/F9/D0 reports. The running daemon remains the USB owner.
No daemon restart, interface claim/detach, audio, MIDI, or DFU operation occurs.

Build: swift build --product MK2USBSpy
Read: sudo Scripts/mk3-settings-capture.sh | tee /tmp/cc-mk3-settings.txt
Test: sudo Scripts/mk3-settings-capture.sh --test | tee /tmp/cc-mk3-settings-test.txt
Pads: sudo Scripts/mk3-settings-capture.sh --pad-sequence | tee /tmp/cc-mk3-pads-live.txt

--test steps F8/F9 brightness and D0 byte 7, then restores exact original reports.
--pad-sequence records existing daemon input while stepping D0 in four phases.
No F3 writes. Writes require the captured MK3 firmware 1.4.6 layout.
Exit codes: 0 success; 1 runtime failure; 2 usage error.
EOF
}
case "${1-}" in -h|--help|help) usage; exit 0 ;; esac
mode=--surface-settings
case "$#:${1-}" in
    0:) ;;
    1:--test) mode=--surface-settings-test ;;
    1:--pad-sequence) mode=--pad-sequence ;;
    *) usage >&2; exit 2 ;;
esac
if [ "$(id -u)" -ne 0 ]; then
    echo 'Administrator access is required. Run with sudo.' >&2
    exit 1
fi
project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
spy="$project_dir/.build/debug/MK2USBSpy"
if [ ! -x "$spy" ]; then
    echo 'Build first: swift build --product MK2USBSpy' >&2
    exit 1
fi
if [ "$mode" = '--pad-sequence' ]; then
    exec /usr/bin/env python3 "$project_dir/Scripts/mk3-pad-bench.py"
fi
exec "$spy" --pid 0x1600 "$mode"
