"""Single-destination reference receiver. Bind to loopback behind a TLS proxy."""
import csv
import datetime
import hmac
import json
import os
import re
import sqlite3
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

UPSERT = "transaction.upsert"
DELETE = "transaction.delete"
BALANCE = "balance.snapshot"
FIELDS = {
    UPSERT: {"op", "account_id", "transaction_id", "date", "amount", "currency", "status"},
    DELETE: {"op", "account_id", "transaction_id"},
    BALANCE: {"op", "account_id", "amount", "currency", "balance_type", "observed_at"},
}


def require(condition):
    if not condition:
        raise ValueError("Invalid request")


def validate(event):
    require(isinstance(event, dict) and all(isinstance(v, str) for v in event.values()))
    op = event.get("op")
    require(op in FIELDS and FIELDS[op] <= event.keys())
    optional = {"merchant", "category"} if op == UPSERT else set()
    require(event.keys() <= FIELDS[op] | optional)
    require(all(event[key] for key in FIELDS[op]))
    if op != DELETE:
        require(re.fullmatch(r"-?[0-9]+(?:\.[0-9]+)?", event["amount"]))
        require(re.fullmatch("[A-Z]{3}", event["currency"]))
    if op == UPSERT:
        require(event["status"] == "posted")
        require(datetime.date.fromisoformat(event["date"]).isoformat() == event["date"])
    if op == BALANCE:
        require(event["balance_type"] in ("booked", "available"))
        date = datetime.datetime.fromisoformat(event["observed_at"].replace("Z", "+00:00"))
        require(date.tzinfo is not None and "T" in event["observed_at"])


def initialize(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS batches(id TEXT PRIMARY KEY);
        CREATE TABLE IF NOT EXISTS transactions(
            account TEXT, id TEXT, payload TEXT, PRIMARY KEY(account, id));
        CREATE TABLE IF NOT EXISTS balances(
            account TEXT, kind TEXT, observed TEXT, payload TEXT,
            PRIMARY KEY(account, kind, observed));
    """)


def apply(db, batch, key):
    require(isinstance(batch, dict) and set(batch) == {"batch_id", "schema_version", "events"})
    require(type(batch["schema_version"]) is int and batch["schema_version"] == 1)
    require(isinstance(key, str) and key and key == batch["batch_id"])
    require(isinstance(batch["events"], list))
    with db:
        if not db.execute("INSERT OR IGNORE INTO batches VALUES (?)", (key,)).rowcount:
            return
        for event in batch["events"]:
            validate(event)
            account = event["account_id"]
            if event["op"] == DELETE:
                db.execute("DELETE FROM transactions WHERE account=? AND id=?",
                           (account, event["transaction_id"]))
            elif event["op"] == UPSERT:
                db.execute("INSERT OR REPLACE INTO transactions VALUES (?, ?, ?)",
                           (account, event["transaction_id"], json.dumps(event)))
            else:
                db.execute("INSERT OR REPLACE INTO balances VALUES (?, ?, ?, ?)",
                           (account, event["balance_type"], event["observed_at"], json.dumps(event)))


def import_file(db, path):
    with open(path, encoding="utf-8-sig", newline="") as file:
        if path.lower().endswith(".csv"):
            import hashlib
            key = "csv-" + hashlib.sha256(file.read().encode()).hexdigest()
            file.seek(0)
            rows = csv.DictReader(file)
            require(set(rows.fieldnames or ()) >= FIELDS[UPSERT] - {"op"})
            batch = {"schema_version": 1, "batch_id": key,
                     "events": [dict(row, op=UPSERT) for row in rows]}
        else:
            batch = json.load(file)
        apply(db, batch, batch["batch_id"])


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        if self.path != "/wallet/events":
            return self.respond(404)
        value = self.headers.get("Authorization", "")
        if not hmac.compare_digest(value.encode(), self.server.bearer):
            return self.respond(401)
        if self.headers.get_content_type() != "application/json":
            return self.respond(415)
        try:
            length = int(self.headers.get("Content-Length", "0"))
            require(0 < length <= 2_000_000)
            apply(self.server.db, json.loads(self.rfile.read(length)), self.headers.get("Idempotency-Key"))
        except (ValueError, OverflowError, RecursionError):
            return self.respond(400)
        except sqlite3.Error:
            return self.respond(503)
        self.respond(204)

    def respond(self, code):
        self.send_response(code)
        self.send_header("Content-Length", "0")
        self.end_headers()


if __name__ == "__main__":
    os.umask(0o077)
    connection = sqlite3.connect("wallet.sqlite")
    initialize(connection)
    if len(sys.argv) == 2:
        import_file(connection, sys.argv[1])
    else:
        token = os.environ.get("WALLET_TOKEN")
        if not token:
            sys.exit("Set WALLET_TOKEN for this destination.")
        with HTTPServer(("127.0.0.1", 8080), Handler) as server:
            server.db = connection
            server.bearer = ("Bearer " + token).encode()
            server.serve_forever()
