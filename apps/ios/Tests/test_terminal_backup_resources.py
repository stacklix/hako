from pathlib import Path
import unittest


class TerminalBackupResourcesTests(unittest.TestCase):
    def test_native_worker_and_library_match_web(self):
        root = Path(__file__).resolve().parents[3]
        native = root / "apps/ios/Hako/Resources"
        web = root / "apps/server/internal/server/web"
        for name in ("connection-backup-worker.js", "connection-backup-argon.js", "connection-backup-LICENSE.txt"):
            with self.subTest(resource=name):
                self.assertEqual((native / name).read_bytes(), (web / name).read_bytes())
