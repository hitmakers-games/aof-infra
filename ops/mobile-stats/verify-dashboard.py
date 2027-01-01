"""Check all localized queries against the disposable reporting database in test.sh."""
import json
import subprocess
import sys
from pathlib import Path

languages = json.loads(Path("labels.json").read_text(encoding="utf-8"))
assert len(languages) == 17
print("BEGIN READ ONLY;")
for language, labels in languages.items():
    assert labels.keys() == languages["ru"].keys()
    dashboard = json.loads(subprocess.check_output([sys.executable, "dashboard.py", "--lang", language]))
    assert dashboard["refresh"] == "15m"
    assert len(dashboard["panels"]) == 18
    for panel in dashboard["panels"]:
        for target in panel["targets"]:
            query = target["rawSql"]
            for key, value in (("${app:sqlstring}", "'ALL'"), ("${world:sqlstring}", "'ALL'"),
                               ("$__timeFrom()", "(now()-interval '29 days')"), ("$__timeTo()", "now()")):
                query = query.replace(key, value)
            assert "$" not in query
            print(query + ";")
print("ROLLBACK;")
