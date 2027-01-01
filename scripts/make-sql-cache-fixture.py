#!/usr/bin/env python3
"""Writes the Chromium SQL disk cache fixture for UsageReaderTests.

Tests/ClaudeProfilesCoreTests/Fixtures/sql-cache/ gets what Claude Desktop for
Windows keeps in Cache/Cache_Data since late 2026: an `index` file and SQLite
shards with Chromium's schema (copied from a real cache, version 8).

- sqldb0: a usage response in two blobs (the reader must join them in order),
  a doomed usage entry that must be ignored, and an unrelated entry.
- sqldb1: a newer usage response, left in sqldb1-wal as a running Claude
  leaves it (never checkpointed), so the reader must replay the WAL.

Run from the repository root: python3 scripts/make-sql-cache-fixture.py
"""

import base64
import os
import shutil
import sqlite3
import tempfile

OUT = os.path.join("Tests", "ClaudeProfilesCoreTests", "Fixtures", "sql-cache")
ORG = "b9589ac7-88be-4169-803d-df4e9199cb77"

# The same zstd body UsageReaderTests uses: five_hour 42 %, seven_day 7 %, both resetting in 2099.
ZSTD_BODY = base64.b64decode(
    "KLUv/QRYFQMAUoUTGpC3OdBV1iSbdsqHN4hT/biaI5EJtMjWfykBjXEBAxOsI5dsPo2Jpx9/PGWoI3VU"
    "FD+jl6222TLxeToA+kB02UELuooZdKIghJWLDswEBgDgQIgWpVjYKcyHKWy4QBR4ufjv"
)

SCHEMA = """
CREATE TABLE resources(res_id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,last_used INTEGER NOT NULL,hints INTEGER NOT NULL,body_end INTEGER NOT NULL,bytes_usage INTEGER NOT NULL,doomed INTEGER NOT NULL,check_sum INTEGER NOT NULL,cache_key_hash INTEGER NOT NULL,cache_key TEXT NOT NULL,head BLOB);
CREATE TABLE blobs(blob_id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,res_id INTEGER NOT NULL,start INTEGER NOT NULL,end INTEGER NOT NULL,check_sum INTEGER NOT NULL,blob BLOB NOT NULL);
CREATE INDEX index_resources_cache_key_hash_doomed ON resources(cache_key_hash, doomed);
CREATE UNIQUE INDEX index_blobs_res_id_start ON blobs(res_id, start);
CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
INSERT INTO meta VALUES('version','8'),('last_compatible_version','8');
"""


def head(date):
    """A pickled response head: binary fields, then NUL-separated raw headers."""
    headers = f"HTTP/1.1 200\0date:{date}\0content-type:application/json\0\0"
    return b"\x5c\x0d\x00\x00\x03\x6d\x47\x8a" + bytes(16) + headers.encode()


def add(db, res_id, key, last_used, date, pieces, doomed=0):
    body_end = sum(len(piece) for piece in pieces)
    db.execute(
        "INSERT INTO resources VALUES(?,?,0,?,?,?,0,?,?,?)",
        (res_id, last_used, body_end, body_end, doomed, res_id * 7919, key, head(date)),
    )
    spans, start = [], 0
    for piece in pieces:
        spans.append((start, piece))
        start += len(piece)
    # Inserted last piece first: the reader has to order them by `start`.
    for start, piece in reversed(spans):
        db.execute("INSERT INTO blobs(res_id,start,end,check_sum,blob) VALUES(?,?,?,0,?)",
                   (res_id, start, start + len(piece), piece))


def url(path):
    return f"1/0/https://claude.ai/api/organizations/{ORG}{path}"


def main():
    shutil.rmtree(OUT, ignore_errors=True)
    os.makedirs(OUT)
    with open(os.path.join(OUT, "index"), "wb") as index:
        index.write(b"SQLCacheWal3")

    # Shard 0: plain database, no WAL.
    db = sqlite3.connect(os.path.join(OUT, "sqldb0"))
    db.execute("PRAGMA page_size=512")
    db.executescript(SCHEMA)
    plain = b'{"five_hour":{"utilization":13.0,"resets_at":null},"seven_day":{"utilization":20.0,"resets_at":null}}'
    # Chromium time: microseconds since 1601. 13441642146754024 is 2026-12-13 13:29:06 UTC.
    add(db, 1, url("/usage?cedar_ember=1&skip_spend=1"), 13441642146754024,
        "Sun, 13 Dec 2026 13:29:00 GMT", [plain[:40], plain[40:]])
    add(db, 2, url("/usage"), 13441746758199472, "Mon, 14 Dec 2026 18:32:30 GMT",
        [b'{"five_hour":{"utilization":99.0,"resets_at":null},"seven_day":null}'], doomed=1)
    add(db, 3, url("/settings"), 13441746758199472, "Mon, 14 Dec 2026 18:32:30 GMT", [b'{"usage":1}'])
    db.commit()
    db.execute("VACUUM")
    db.close()

    # Shard 1: the newer response only in the WAL. Copy the files while the
    # connection is open, so SQLite can't fold the WAL back in on close.
    work = tempfile.mkdtemp()
    try:
        path = os.path.join(work, "sqldb1")
        db = sqlite3.connect(path)
        db.execute("PRAGMA page_size=512")
        db.executescript(SCHEMA)
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA wal_autocheckpoint=0")
        add(db, 1, url("/usage?via=plan&pace=1"), 13441746758199472, "Mon, 14 Dec 2026 18:32:30 GMT", [ZSTD_BODY])
        db.commit()
        shutil.copyfile(path, os.path.join(OUT, "sqldb1"))
        shutil.copyfile(path + "-wal", os.path.join(OUT, "sqldb1-wal"))
        db.close()
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
