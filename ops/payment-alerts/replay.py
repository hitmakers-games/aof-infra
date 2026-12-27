"""Read only scalar aggregates via a local Loki port-forward. No Grafana writes."""
from datetime import datetime
import json
from urllib.parse import urlencode
from urllib.request import urlopen

from rules import SIGNALS, expression

LOKI = "http://127.0.0.1:13100/loki/api/v1/query"
CONTROL = ('sum(count_over_time({env="prod-en",service="tomcat"} '
           '|= "Play test purchase on production" [5m])) or vector(0)')


def count(expr, at):
    params = urlencode({"query": expr, "time": int(datetime.fromisoformat(at + "+00:00").timestamp())})
    with urlopen(LOKI + "?" + params, timeout=30) as response:
        data = json.load(response)["data"]
    if data["resultType"] != "vector" or len(data["result"]) != 1 or data["result"][0]["metric"]:
        raise ValueError("Expected a single unlabelled aggregate")
    return int(data["result"][0]["value"][1])


def replay(at, config_count, test_count):
    hits = {}
    for signal in SIGNALS:
        if "EN" not in signal.worlds:
            continue
        value = count(expression("EN", signal), at)
        if signal.key == "telemetry":
            if value == 0:
                raise RuntimeError(f"{at} missing historical Tomcat data")
        elif value:
            hits[signal.key] = value
    tests = count(CONTROL, at)
    print(at, "UTC", hits, "test rejections", tests, flush=True)
    expected = {"play-config": config_count} if config_count else {}
    if hits != expected or tests != test_count:
        raise RuntimeError("Unexpected incident replay result")


if __name__ == "__main__":
    replay("2026-12-25T13:32", 1, 0)
    replay("2026-12-26T06:10", 8, 0)
    replay("2026-12-26T08:18", 1, 0)
    replay("2026-12-26T09:18", 0, 0)
    replay("2026-12-26T09:25", 0, 4)
    replay("2026-12-26T09:30", 0, 2)
