from pathlib import Path
import runpy
import tempfile
from unittest.mock import patch
import unittest


class Recovery(unittest.TestCase):
    def test_repair(self):
        g = runpy.run_path(str(Path(__file__).with_name("rdnet-xui-recovery.py")))["recover"]
        with tempfile.TemporaryDirectory() as d:
            base = Path(d)
            live = base / "live"
            good = base / "verified"
            good.write_bytes(b"a" * 12288)
            live.write_bytes(b"a" * 8192 + b"b" * 4096)
            calls = []
            state = ["active"]

            def ctl(*args):
                if args[0] == "show":
                    return "enabled" if args[2] == "UnitFileState" else state[0]
                calls.append(args[0])
                if args[0] == "start":
                    state[0] = "active"

            g.__globals__.update(BASE=base, LIVE=live, HASH=g.__globals__["sha"](good), ctl=ctl)
            with patch("time.sleep"), patch("subprocess.check_output", return_value=b"xray"):
                g()
                self.assertFalse(calls)
                state[0] = "failed"
                g()
                self.assertEqual(live.read_bytes(), good.read_bytes())
                state[0] = "failed"
                g()
                self.assertEqual(calls, ["reset-failed", "start"])
                (base / "last").unlink()
                good.write_bytes(b"bad")
                with self.assertRaises(RuntimeError):
                    g()


if __name__ == "__main__":
    unittest.main()
