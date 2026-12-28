"""Requires PyJWT and the observability administrator context. Never print the token."""
import argparse
import base64
import datetime
import os
from pathlib import Path
import subprocess
import time

import jwt

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("world", choices=("RU", "EN"))
parser.add_argument("output", type=Path)
args = parser.parse_args()
raw = subprocess.check_output(["kubectl", "--context", "admin@aof-k8s", "-n", "observability",
    "get", "secret", "aof-stats-signing", "-o", "jsonpath={.data.jwt}"])
secret = base64.b64decode(raw, validate=True)
if len(secret) < 32:
    raise SystemExit("Missing signing secret")
now = int(time.time())
expires = now + 365 * 86400
token = jwt.encode({"role": "mobile_" + args.world.lower(), "sub": args.world, "iat": now,
                    "iss": "hitmakers-mobile", "aud": "aof-mobile-ingest", "exp": expires},
                   secret, algorithm="HS256")
with os.fdopen(os.open(args.output, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600), "w") as stream:
    stream.write(token + "\n")
print("Expires", datetime.datetime.fromtimestamp(expires, tz=datetime.timezone.utc).isoformat())
