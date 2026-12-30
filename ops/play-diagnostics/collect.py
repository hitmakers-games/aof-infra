#!/usr/bin/env python3
"""Read only the restricted projection. A world credential never leaves the game host."""
import http.client
import json
import os
from pathlib import Path
import subprocess
import sys

QUERY = """SELECT row_to_json(r) FROM play_report.recent r ORDER BY placed DESC LIMIT 5000"""
FIELDS = {"world", "fingerprint", "placed", "player", "nickname", "pack", "state"}


def send(rows, token):
    connection = http.client.HTTPSConnection("grafana.k8s.zazer.fun", timeout=12)
    try:
        connection.request("POST", "/rpc/aof_play_import_v1",
                           json.dumps({"batch": rows}, ensure_ascii=False).encode("utf-8"),
                           {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
        response = connection.getresponse()
        if response.status != 200 or json.loads(response.read(32)) != len(rows):
            sys.exit("Play import failed, HTTP %d" % response.status)
    finally:
        connection.close()


def main():
    world = os.environ["WORLD"]
    if world not in ("RU", "EN"):
        sys.exit("Unknown world")
    os.environ["PGOPTIONS"] = ("-c default_transaction_read_only=on -c statement_timeout=5000 "
                               "-c lock_timeout=1500 -c max_parallel_workers_per_gather=0")
    result = subprocess.check_output(["psql", "-XqAt", "-v", "ON_ERROR_STOP=1",
                                      "service=game", "-c", QUERY], timeout=10)
    rows = [json.loads(row) for row in result.splitlines()]
    if any(set(row) != FIELDS or row["world"] != world for row in rows):
        sys.exit("Unexpected projection or world")
    token = Path("/etc/mobile-stats/ingest.token").read_text().strip()
    for start in range(0, max(1, len(rows)), 75):
        send(rows[start:start+75], token)
    print("Play checkouts refreshed: %d" % len(rows))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, http.client.HTTPException, subprocess.SubprocessError) as error:
        sys.exit("Play export failed: " + type(error).__name__)
