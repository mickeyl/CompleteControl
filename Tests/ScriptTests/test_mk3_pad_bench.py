import importlib.util
from pathlib import Path
import sys
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "Scripts/mk3-pad-bench.py"
SPEC = importlib.util.spec_from_file_location("mk3_pad_bench", SCRIPT)
BENCH = importlib.util.module_from_spec(SPEC)
sys.path.insert(0, str(SCRIPT.parent))
try:
    SPEC.loader.exec_module(BENCH)
finally:
    sys.path.pop(0)


class MK3PadBenchTests(unittest.TestCase):
    def test_passive_record_preserves_hardware_bytes_and_daemon_time(self):
        raw = bytes([2, 12, 0x10, 0xA0]).ljust(64, b"\0")
        record_id, record = BENCH.format_input(b"in @abcdef " + raw.hex(" ").encode(), 42)
        self.assertEqual(record_id, 2)
        self.assertIn("timestamp=11259375 clock=daemon-monotonic-ns", record)
        self.assertIn("seq=42 len=64", record)
        self.assertEqual(bytes.fromhex(record.split("data=", 1)[1]), raw)

    def test_other_messages_do_not_become_hid_input(self):
        self.assertIsNone(BENCH.format_input(b"midi @abc 09 90 3c 7f", 1))
        self.assertIsNone(BENCH.format_input(b"ok registered", 1))

    def test_malformed_input_fails_instead_of_fabricating_samples(self):
        for line in [b"in @abc", b"in @xyz 02", b"in @abc zz", b"in @abc " + b"00 " * 65]:
            with self.subTest(line=line):
                with self.assertRaises(ValueError):
                    BENCH.format_input(line, 1)


if __name__ == "__main__":
    unittest.main()
