import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "Scripts" / "mk3-pad-summary.py"
SPEC = importlib.util.spec_from_file_location("mk3_pad_summary", SCRIPT)
SUMMARY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SUMMARY)


def report(*triplets):
    raw = bytes([2]) + b"".join(bytes(triplet) for triplet in triplets)
    return "timestamp=1 endpoint=0x83 interface=4 type=interrupt seq=1 len=64 data=" + raw.ljust(64, b"\0").hex(" ") + "\n"


class MK3PadSummaryTests(unittest.TestCase):
    def test_native_records_stay_separate_from_touch_and_pressure(self):
        capture = "PAD_CAPTURE sensitivity=75 seconds=20 physical_pad=1 hardware_index=12\n"
        capture += report((12, 0x10, 0xA0), (13, 0x40, 0))
        capture += report((12, 0x40, 0xFF))
        capture += report((12, 0x30, 0))
        capture += report((12, 0, 20))
        capture += report((12, 0x10, 0xE2))
        # Another pad's native strike must not enter Pad 1's statistics.
        capture += report((0, 0x1F, 0xFF))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "capture.txt"
            path.write_text(capture)
            result = SUMMARY.summarize(path, 1)
            self.assertEqual(result["raw_strike_records"], {"count": 2, "minimum": 160, "median": 193.0, "maximum": 226})
            self.assertEqual(result["raw_touch_records"]["count"], 1)
            self.assertEqual(result["raw_pressure_records"]["maximum"], 255)
            self.assertEqual(result["raw_release_record_count"], 1)
            cli = subprocess.run([sys.executable, str(SCRIPT), str(path), "--json"], capture_output=True, text=True)
            self.assertEqual(cli.returncode, 0, cli.stderr)
            self.assertEqual(json.loads(cli.stdout), [result])

    def test_pressure_only_does_not_become_a_strike(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "pressure.txt"
            path.write_text("PAD_CAPTURE sensitivity=25\n" + report((12, 0x4F, 0xFF)))
            result = SUMMARY.summarize(path, 1)
            self.assertEqual(result["raw_strike_records"]["count"], 0)
            self.assertIsNone(result["raw_strike_records"]["median"])

    def test_sequence_separates_phases_and_ignores_release_grace(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "sequence.txt"
            path.write_text("PAD_CAPTURE sensitivity=75 phase=1\n" + report((12, 0x10, 160)) +
                            "PAD_CAPTURE_END phase=1\n" + report((12, 0x1F, 255)) +
                            "PAD_CAPTURE sensitivity=25 phase=2\n" + report((12, 0x10, 200)) +
                            "PAD_CAPTURE_END phase=2\n")
            results = SUMMARY.summarize_all(path, 1)
            self.assertEqual([r["sensitivity"] for r in results], [75, 25])
            self.assertEqual([r["phase"] for r in results], [1, 2])
            self.assertEqual([r["raw_strike_records"]["median"] for r in results], [160, 200])

    def test_missing_metadata_and_short_reports_fail(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "invalid.txt"
            path.write_text(report((12, 0x10, 0xA0)))
            with self.assertRaisesRegex(ValueError, "missing PAD_CAPTURE"):
                SUMMARY.summarize(path, 1)
            path.write_text("PAD_CAPTURE sensitivity=75\ntimestamp=1 endpoint=0x83 interface=4 data=02 0c 10\n")
            with self.assertRaisesRegex(ValueError, "64-byte"):
                SUMMARY.summarize(path, 1)

    def test_retained_hardware_capture(self):
        fixture = SCRIPT.parents[1] / "Tests/Fixtures/MK3SurfaceSettings/pad-sequence.log.gz"
        results = SUMMARY.summarize_all(fixture, 1)
        self.assertEqual([r["sensitivity"] for r in results], [75, 25, 100, 75])
        self.assertEqual([r["pad_reports"] for r in results], [46, 75, 81, 98])
        self.assertEqual([r["raw_strike_records"]["count"] for r in results], [9, 3, 0, 3])
        self.assertEqual([r["raw_touch_records"]["count"] for r in results], [0, 7, 12, 14])


if __name__ == "__main__":
    unittest.main()
