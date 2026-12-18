import http.client
import json
import sqlite3
import tempfile
import threading
import unittest
from decimal import Decimal
from http.server import HTTPServer
from pathlib import Path

import receiver

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "Fixtures"


class ReceiverTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(dir=ROOT / "Receiver")
        self.addCleanup(self.folder.cleanup)
        self.path = str(Path(self.folder.name) / "test.sqlite")
        self.db = sqlite3.connect(self.path, check_same_thread=False)
        self.addCleanup(self.db.close)
        receiver.initialize(self.db)
        self.batch = json.loads((FIXTURES / "test.json").read_text())

    def test_crash_after_commit(self):
        key = self.batch["batch_id"]
        receiver.apply(self.db, self.batch, key)
        self.db.close()  # reply was never received
        with sqlite3.connect(self.path) as db:
            receiver.apply(db, self.batch, key)
            self.assertEqual(db.execute("SELECT COUNT(*) FROM transactions").fetchone(), (1,))
            self.assertEqual(db.execute("SELECT COUNT(*) FROM batches").fetchone(), (1,))
            delete = {"batch_id": "remove", "schema_version": 1, "events": [
                {"op": receiver.DELETE, "account_id": "demo-card", "transaction_id": "demo-42"}]}
            receiver.apply(db, delete, "remove")
            receiver.apply(db, self.batch, key)
            self.assertEqual(db.execute("SELECT COUNT(*) FROM transactions").fetchone(), (0,))

    def test_atomic_rejection(self):
        self.batch["events"].append({"op": receiver.UPSERT})
        with self.assertRaises(ValueError):
            receiver.apply(self.db, self.batch, self.batch["batch_id"])
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM batches").fetchone(), (0,))
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM transactions").fetchone(), (0,))

    def test_import_files(self):
        for extension in ("csv", "json"):
            receiver.import_file(self.db, str(FIXTURES / ("demo." + extension)))
            items = [json.loads(row[0]) for row in self.db.execute("SELECT payload FROM transactions")]
            self.assertEqual(len(items), 15)
            self.assertEqual(sum(-Decimal(e["amount"]) for e in items if e["category"] in ("purchase", "refund")),
                             Decimal("688.29"))
            self.assertEqual(sum(e["merchant"] == "Café Luna" for e in items), 2)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM balances").fetchone(), (3,))

    def test_http(self):
        with HTTPServer(("127.0.0.1", 0), receiver.Handler) as server:
            server.db = self.db
            server.bearer = b"Bearer synthetic"
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                for token, key, status in [("bad", "demo-batch-001", 401), ("synthetic", "bad", 400),
                                           ("synthetic", "demo-batch-001", 204), ("synthetic", "demo-batch-001", 204)]:
                    client = http.client.HTTPConnection(*server.server_address, timeout=5)
                    client.request("POST", "/wallet/events", json.dumps(self.batch),
                                   {"Authorization": "Bearer " + token, "Idempotency-Key": key,
                                    "Content-Type": "application/json"})
                    self.assertEqual(client.getresponse().status, status)
                    client.close()
            finally:
                server.shutdown()
                thread.join()
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM transactions").fetchone(), (1,))


if __name__ == "__main__":
    unittest.main()
