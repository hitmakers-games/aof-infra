"""Upload at most 28 aggregate rows. Do not send individual events or display credentials."""
import csv
import json
import os
from pathlib import Path
import sys
import urllib.error
import urllib.request

URL = "https://grafana.k8s.zazer.fun/rpc/aof_mobile_ingest_v1"
FIELDS = ("world day app captured aligned dau newcomers mau month_new gross net payers "
          "active_payers cohort r1 r2 r7 r30 revenue30").split()


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def payload(stream, world, first, last, oldest):
    rows = []
    for row in csv.reader(stream):
        if len(row) != len(FIELDS) or row[0] != world or row[2] not in ("ANDROID", "IOS", "RUSTORE", "ALL"):
            raise ValueError("Unexpected aggregate format")
        rows.append(dict(zip(FIELDS, (value or None for value in row))))
    if not 0 < len(rows) == 4 * (first - last + 1) <= 28:
        raise ValueError("Incomplete aggregate batch")
    return dict(batch=rows, first_age=first, last_age=last, oldest=oldest)


def main():
    data = payload(sys.stdin, os.environ["WORLD"], *map(int, sys.argv[1:]))
    token = Path("/etc/mobile-stats/ingest.token").read_text().strip()
    req = urllib.request.Request(URL, json.dumps(data).encode(), headers={
        "Authorization": "Bearer " + token, "Content-Type": "application/json", "Accept": "application/json"})
    try:
        with urllib.request.build_opener(NoRedirect()).open(req, timeout=15) as result:
            age = json.load(result)
    except urllib.error.HTTPError as error:
        sys.exit("Aggregate upload failed, HTTP %d" % error.code)
    if type(age) is not int or not (age == -1 or 2 <= age <= data["oldest"]):
        sys.exit("Invalid aggregate acknowledgement")
    print(age)


if __name__ == "__main__":
    main()
