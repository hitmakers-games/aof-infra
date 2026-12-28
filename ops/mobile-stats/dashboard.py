"""Generate the Grafana dashboard for the finance team's private organization."""
import argparse
import json
from pathlib import Path

languages = json.loads(Path(__file__).with_name("labels.json").read_text(encoding="utf-8"))
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--lang", choices=languages, default="ru")
parser.add_argument("--default-world", choices=["ALL", "RU", "EN"], default="ALL")
args = parser.parse_args()
text = languages[args.lang]


def literal(key):
    return "'" + text[key].replace("'", "''") + "'"


DS = {"type": "postgres", "uid": "aof-mobile-stats"}
WORLD = "${world:sqlstring}"
APP = "${app:sqlstring}"
MSK_DAY = "(now() AT TIME ZONE 'Europe/Moscow')::date"
# Before the MSK cutover the EN app day starts at 03:00 Moscow time. Show the
# ongoing GMT day in EN until midnight GMT, instead of an artificial zero.
DAY = f"""CASE WHEN {WORLD}='EN' AND (now() AT TIME ZONE 'GMT')::date < {MSK_DAY}
         AND NOT EXISTS (SELECT 1 FROM mobile.report WHERE world='EN' AND day={MSK_DAY} AND aligned)
         THEN (now() AT TIME ZONE 'GMT')::date ELSE {MSK_DAY} END"""
TIME = "(day::timestamp AT TIME ZONE 'Europe/Moscow')"
RANGE = "day BETWEEN ($__timeFrom()::timestamptz AT TIME ZONE 'Europe/Moscow')::date AND ($__timeTo()::timestamptz AT TIME ZONE 'Europe/Moscow')::date"
RANGE += f" AND day <= {DAY}"
TODAY = f"world={WORLD} AND app={APP} AND day={DAY}"
CURRENT = f"FROM mobile.report WHERE {TODAY}"
SELECTED = f"FROM mobile.report WHERE world={WORLD} AND app={APP} AND {RANGE}"
LABEL = f"""CASE app WHEN 'ANDROID' THEN 'Google Play' WHEN 'IOS' THEN 'App Store'
           WHEN 'RUSTORE' THEN 'RuStore' ELSE {literal('all')} END"""
panels = []


def variable(name, title, labels):
    selected = args.default_world if name == "world" else "ALL"
    return dict(type="custom", name=name, label=title, multi=False, includeAll=False,
                current={"text": labels[selected], "value": selected},
                query=", ".join(f"{label} : {value}" for value, label in labels.items()))


def panel(kind, title, pos, sql, unit="short", options=None, description="", color=None):
    x, y, w, h = pos
    field = dict(unit=unit, noValue="—", color=dict(mode="palette-classic"))
    if color:
        field.update(color=dict(mode="fixed", fixedColor=color))
    if kind == "timeseries":
        field.update(custom=dict(lineWidth=2, fillOpacity=3, drawStyle="line", showPoints="auto",
                                 spanNulls=False, pointSize=4, axisSoftMin=0))
        options = dict(legend=dict(displayMode="list", placement="bottom", showLegend=True),
                       tooltip=dict(mode="multi", sort="desc"))
    result = dict(id=len(panels)+1, type=kind, title=title, description=description,
                  gridPos=dict(x=x, y=y, w=w, h=h), datasource=DS,
                  fieldConfig={"defaults": field, "overrides": []}, options=options or {},
                  targets=[dict(rawSql=sql, rawQuery=True, editorMode="code", refId="A", datasource=DS,
                                format="time_series" if kind == "timeseries" else "table")])
    if kind == "timeseries":
        result["fieldConfig"]["overrides"] = [
            {"matcher": {"id": "byName", "options": name},
             "properties": [{"id": "color", "value": dict(mode="fixed", fixedColor=shade)}]}
            for name, shade in {"Google Play": "#168477", "App Store": "#3676d9", "RuStore": "#d37b26",
                                text["all"]: "#7163df", "RU": "#7163df", "EN": "#168477"}.items()]
    panels.append(result)
    return result


stat = dict(reduceOptions=dict(values=False, calcs=["last"], fields="/.*/"), textMode="value",
            colorMode="value", graphMode="none", justifyMode="center", orientation="horizontal")
panel("stat", "", (0, 0, 24, 2), f"""
SELECT CASE WHEN max(captured) IS NULL THEN {literal('missing')}
            WHEN bool_or(stale) THEN {literal('stale')}
            ELSE {literal('today')} || '  ·  ' || to_char(min(captured) AT TIME ZONE 'Europe/Moscow','DD.MM  HH24:MI') || ' MSK' END
       || CASE WHEN EXISTS (SELECT 1 {SELECTED} AND NOT aligned) THEN '  ·  ' || {literal('local')} ELSE '' END AS status
{CURRENT}""", "none", dict(stat, text=dict(valueSize=16), reduceOptions=dict(values=True, fields="/.*/", calcs=[])), color="text")
for i, (metric, label, suffix, color) in enumerate([
        ("dau", "DAU", "", "purple"), ("newcomers", text["newcomers"], "", "blue"),
        ("gross", text["gross"], " ₽", "green"), ("payers", text["payers"], "", "orange")]):
    panel("stat", label, (i*6, 2, 6, 4), f"""
SELECT trim_scale({metric}::numeric)::text || '{suffix}' ||
       CASE WHEN prev_{metric}>0 AND NOT stale
            THEN '   ' || CASE WHEN {metric}>prev_{metric} THEN '+' ELSE '' END ||
                 round(100.0*({metric}-prev_{metric})/prev_{metric},1)::text || '%'
            ELSE '' END AS "{label}"
{CURRENT}""", "none", dict(stat, reduceOptions=dict(values=True, fields="/.*/", calcs=[])),
          text["versus"], color)

table = panel("table", text["summary"], (0, 6, 24, 7), f"""
SELECT {LABEL} AS "{text['app']}", dau AS "DAU", newcomers AS "{text['newcomers']}", mau AS "MAU",
       gross AS "{text['gross']}, ₽", net AS "{text['net']}, ₽", payers AS "{text['payers']}",
       arpu AS "ARPU, ₽", arppu AS "ARPPU, ₽", conversion AS "{text['conversion']}, %"
FROM mobile.report WHERE day={DAY} AND world={WORLD} AND ({APP}='ALL' OR app={APP})
ORDER BY CASE app WHEN 'ANDROID' THEN 1 WHEN 'IOS' THEN 2 WHEN 'RUSTORE' THEN 3 ELSE 4 END""",
              "none", dict(showHeader=True, cellHeight="sm"),
              text["dedup"])
table["fieldConfig"]["overrides"] = [{"matcher": {"id": "byName", "options": text["app"]},
                                     "properties": [{"id": "custom.width", "value": 150}]},
                                    {"matcher": {"id": "byRegexp", "options": f"/^(?!{text['app']}).+/"},
                                     "properties": [{"id": "custom.minWidth", "value": 72}]}]


def by_app(metric):
    return f"""SELECT {TIME} AS time, {metric} AS value, {LABEL} AS metric
    FROM mobile.report WHERE world={WORLD} AND ({APP}='ALL' OR app={APP}) AND {RANGE}
    ORDER BY 1,3"""


for n, (key, title, unit) in enumerate([
        ("dau", text["appsMetric"], "short"), ("newcomers", text["newMetric"], "short"),
        ("gross", text["operators"], "suffix: ₽"), ("payers", text["payerMetric"], "short"),
        ("mau", "MAU " + text["mtd"], "short"), ("conversion", text["convMetric"], "percent"),
        ("arpu", "ARPU", "suffix: ₽"), ("arppu", "ARPPU", "suffix: ₽")]):
    panel("timeseries", title, (n%2*12, 13+n//2*8, 12, 8), by_app(key), unit)
panel("timeseries", text["retention"], (0, 45, 12, 8),
      f'SELECT {TIME} AS time, r1 AS "R1",r2 AS "R2",r7 AS "R7",r30 AS "R30" {SELECTED} ORDER BY 1',
      "percent", description=text["retentionTip"])
panel("timeseries", text["ltvMetric"], (12, 45, 12, 8),
      f'SELECT {TIME} AS time, ltv30 AS "LTV 30" {SELECTED} ORDER BY 1',
      "suffix: ₽", description=text["lifetimeTip"])
for index, (key, label, unit) in enumerate([("dau", "DAU", "none"), ("gross", text["gross"], "suffix: ₽")]):
    panel("timeseries", label + " " + text["worlds"], (index*12, 53, 12, 8),
          f"""SELECT {TIME} AS time, {key} AS value, world AS metric FROM mobile.report
              WHERE {RANGE} AND app={APP} AND world<>'ALL' AND ({WORLD}='ALL' OR world={WORLD}) ORDER BY 1,3""", unit)

dashboard = dict(uid="aof-mobile", title="Mirrorland · " + text["mobile"], tags=["Mirrorland", "mobile"],
                 schemaVersion=39, timezone="Europe/Moscow", refresh="15m", editable=False,
                 time={"from": "now-29d/d", "to": "now"}, panels=panels,
                 templating={"list": [
                     variable("world", text["world"], {"ALL": "RU + EN", "RU": "RU", "EN": "EN"}),
                     variable("app", text["app"], {"ALL": text["any"], "ANDROID": "Google Play",
                                                    "IOS": "App Store", "RUSTORE": "RuStore"})]})
if __name__ == "__main__":
    print(json.dumps(dashboard, ensure_ascii=False, indent=2))
