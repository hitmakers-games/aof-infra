"""Print SQL to validate all localized panels against the disposable reporting DB."""
import json
from pathlib import Path
import subprocess
import sys

languages = json.loads(Path("labels.json").read_text(encoding="utf-8"))
assert len(languages) == 17
for lang, text in languages.items():
    assert set(text) == set(languages["ru"]) and all(text.values())
    board = json.loads(subprocess.check_output([sys.executable, "-B", "dashboard.py", "--lang", lang]))
    assert len(board["panels"]) == 9
    for panel in board["panels"]:
        assert panel["datasource"]["uid"] == "aof-mobile-stats"
        for target in panel["targets"]:
            for world, outcome in (("EN", "ALL"), ("ALL", "CANCELED"), ("RU", "ERROR")):
                sql = target["rawSql"].replace("$__timeFilter(placed)", "true")
                sql = sql.replace("${world:sqlstring}", "'"+world+"'").replace("${outcome:sqlstring}", "'"+outcome+"'")
                assert "$" not in sql and "fingerprint" not in sql
                print(sql + ";")
