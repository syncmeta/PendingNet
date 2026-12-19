import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch
from config import bootstrap
from traffic import collect, report


class AccountingTests(unittest.TestCase):
    def test_separate_and_combined(self):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder)
            log = state / "bytes"
            log.write_bytes(b"a 11 22\nb 33 44\na 1 1\na 5")
            relay = collect(log, state, False)
            result = report({"a": {"upload": 1, "download": 2}}, relay)
            self.assertEqual(result["total"], {"upload": 46, "download": 69})
            self.assertEqual(result["users"]["a"], {"upload": 13, "download": 25})
            self.assertEqual(result["relay"]["a"], {"upload": 12, "download": 23})

    @patch("traffic.reopen")
    def test_rotation_and_interrupted_cleanup(self, reopen):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder)
            log = state / "bytes"
            old = state / "bytes.pending"
            old.write_bytes(b"a 10 30\n")
            log.write_bytes(b"a 2 5\n")
            with patch.object(Path, "unlink", side_effect=OSError):
                with self.assertRaises(OSError):
                    collect(log, state, True)
            expected = {"a": {"upload": 12, "download": 35}}
            self.assertEqual(collect(log, state, False), expected)
            collect(log, state, True)
            self.assertEqual(collect(log, state, False), expected)
            self.assertFalse(old.exists())
            reopen.assert_called_once()

    @patch("traffic.reopen", return_value=False)
    def test_deferred_reopen_keeps_pending_bytes(self, reopen):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder)
            log = state / "bytes"
            old = state / "bytes.pending"
            old.write_bytes(b"user 12 34\n")
            collect(log, state, True)
            self.assertTrue(old.exists())
            self.assertEqual(collect(log, state, False)["user"]["download"], 34)

    def test_ambiguous_or_invalid_accounts(self):
        for users in [{}, {"a": "same", "b": "same"}, {"bad name": "abc"}, {"x": ""}]:
            with self.assertRaises(ValueError):
                bootstrap("127.0.0.1", 19444, "cert", "key", users)
