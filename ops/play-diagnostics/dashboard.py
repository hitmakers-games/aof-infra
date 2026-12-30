"""Generate one localized Grafana 12 dashboard for the restricted business organization."""
import argparse
import json
from pathlib import Path

languages = json.loads(Path(__file__).with_name("labels.json").read_text(encoding="utf-8"))
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--lang", choices=languages, default="ru")
args = parser.parse_args()
t = languages[args.lang]
ds = {"type": "postgres", "uid": "aof-mobile-stats"}
panels = []
outcomes = dict(CREDITED="credited", CANCELED="canceled", ERROR="error", DELIVERY_ERROR="deliveryError",
                PENDING="pending", PURCHASED="purchased", GRANTING="granting", REFUNDED="refunded", UNKNOWN="unknown")
world = "${world:sqlstring}"
result = "${outcome:sqlstring}"
scope = f"({world}='ALL' OR world={world})"
selected = f"FROM mobile.play_diagnostics WHERE $__timeFilter(placed) AND {scope}"
filtered = selected + f" AND ({result}='ALL' OR outcome={result})"


def literal(value):
    return "'" + value.replace("'", "''") + "'"


def mapping(column, names, fallback):
    cases = " ".join(f"WHEN {literal(str(x))} THEN {literal(y)}" for x, y in names.items())
    return f"(CASE {column} {cases} ELSE {fallback} END)"


def variable(name, title, labels, default):
    return dict(type="custom", name=name, label=title, multi=False, includeAll=False,
                current={"text": labels[default], "value": default},
                query=", ".join(f"{label} : {value}" for value, label in labels.items()))


def panel(kind, title, pos, sql, color="text"):
    x, y, w, h = pos
    field = dict(noValue="—", color=dict(mode="fixed", fixedColor=color))
    options = dict(colorMode="value", graphMode="none", textMode="value", justifyMode="center",
                   reduceOptions=dict(values=False, calcs=["lastNotNull"], fields="/.*/"))
    if kind == "table":
        field.update(custom=dict(align="auto", filterable=True, minWidth=60))
        options = dict(showHeader=True, cellHeight="sm", enablePagination=True)
    obj = dict(id=len(panels)+1, type=kind, title=title, gridPos=dict(x=x, y=y, w=w, h=h), datasource=ds,
               fieldConfig={"defaults": field, "overrides": []}, options=options,
               targets=[dict(rawSql=sql, rawQuery=True, editorMode="code", refId="A", datasource=ds, format="table")])
    panels.append(obj)
    return obj


def override(table, field, props):
    table["fieldConfig"]["overrides"].append(dict(
        matcher=dict(id="byName", options=field),
        properties=[dict(id=k, value=v) for k, v in props.items()]))


status = panel("stat", "", (0, 0, 24, 2), f"""
SELECT concat({literal(t['coverage'])}, '  ', count(build), ' / ', count(*), '         ·         ',
 {literal(t['last'])}, '  ', (SELECT string_agg(world||' '||coalesce(
 floor(extract(epoch FROM now()-seen)/60)::int||' '||{literal(t['seen'])}, {literal(t['missing'])}), '    ·    ' ORDER BY world)
 FROM (VALUES ('EN'),('RU')) worlds(world) LEFT JOIN mobile.play_refresh USING(world) WHERE {scope})) AS info
{selected}""")
status["options"]["text"] = {"valueSize": 20}
metrics = [
    ("attempts", "count(*)", "blue"),
    ("credited", "count(*) FILTER(WHERE outcome='CREDITED')", "green"),
    ("canceled", "count(*) FILTER(WHERE outcome='CANCELED')", "orange"),
    ("error", "count(*) FILTER(WHERE outcome='ERROR')", "red"),
    ("deliveryError", "count(*) FILTER(WHERE outcome='DELIVERY_ERROR')", "purple"),
    ("unknown", "count(*) FILTER(WHERE outcome='UNKNOWN')", "text"),
]
for i, (label, expr, color) in enumerate(metrics):
    if label in ("canceled", "error", "deliveryError"):
        expr = f"CASE WHEN count(build)>0 THEN {expr} END"
    panel("stat", t[label], (i*4, 2, 4, 4), f"SELECT {expr} AS n {selected}", color)

billing = {-3: "SERVICE_TIMEOUT", -2: "FEATURE_NOT_SUPPORTED", -1: "SERVICE_DISCONNECTED",
           1: "USER_CANCELED", 2: "SERVICE_UNAVAILABLE", 3: t["billing"], 4: t["unavailable"],
           5: "DEVELOPER_ERROR", 6: "ERROR", 7: t["owned"], 8: "ITEM_NOT_OWNED", 12: t["network"]}
products = {0: t["unavailable"], 1: "UNKNOWN", 2: "INVALID_PRODUCT_ID_FORMAT", 3: "PRODUCT_NOT_FOUND",
            4: t["declined"], 5: "NOT_ELIGIBLE_FOR_CROSS_SELL"}
guards = {1: "ACTIVITY_CLOSED", 2: "PLAYER_CHANGED", 3: "NO_ROUTE", 4: "INVALID_INPUT",
          5: "STORE_REGION", 6: "BACKGROUND", 7: "SESSION_CHANGED"}
reason = f"""CASE
    WHEN step='DELIVERY' THEN CASE WHEN detail=1 THEN 'DELIVERY_TIMEOUT'
         WHEN detail=2 THEN 'WEBVIEW_UNAVAILABLE' WHEN code=0 THEN 'NO_HTTP_RESPONSE' ELSE 'HTTP '||code END
    WHEN step='VALIDATION' THEN {mapping('code', guards, "'APP'")}
    WHEN step='UNAVAILABLE' THEN {mapping('code', products, "'PRODUCT'")}||' ('||code||')'
    WHEN step IN ('RESULT','PRODUCT','LAUNCH') THEN
        (CASE WHEN detail=1 THEN {literal(t['insufficient'])}
              WHEN detail=2 THEN 'USER_INELIGIBLE' ELSE {mapping('code', billing, "'PLAY'")} END)
        ||' ('||code||CASE WHEN detail>0 THEN '/'||detail ELSE '' END||')'
    WHEN step='EMPTY' THEN 'OK · NO_RECEIPT'
    WHEN step='ACCEPTED' THEN 'HTTP '||code
    ELSE '—' END"""
outcome_text = mapping("outcome", {k: t[v] for k, v in outcomes.items()}, "outcome")
table = panel("table", t["attempts"]+"  ·  Google Play", (0, 6, 24, 13), f"""
SELECT to_char(placed AT TIME ZONE 'Europe/Moscow','DD.MM.YY HH24:MI:SS') AS "{t['when']}",
       world AS "{t['world']}", player AS "ID", nickname AS "{t['name']}", pack AS "{t['product']}",
       {outcome_text} AS "{t['result']}", {reason} AS "{t['reason']}",
       coalesce(step,'—') AS "{t['step']}", coalesce(build::text,'—') AS "{t['build']}"
{filtered} ORDER BY placed DESC LIMIT 5000""")
table["description"] = t["firstTip"]
for field, width in [(t["when"], 156), (t["world"], 70), ("ID", 96), (t["name"], 148), (t["product"], 105),
                     (t["step"], 130), (t["build"], 100)]:
    override(table, field, {"custom.width": width})
colors = {t[label]: dict(color=color, index=i) for i, (label, _, color) in enumerate(metrics[1:])}
override(table, t["result"], {"custom.width": 174, "custom.cellOptions": dict(type="color-text"),
                              "mappings": [dict(type="value", options=colors)]})
panel("table", t["errors"], (0, 19, 24, 8), f"""
SELECT step AS "{t['step']}", {reason} AS "{t['reason']}", count(*) AS "{t['attempts']}",
       count(DISTINCT (world,player)) AS "ID", build AS "{t['build']}"
{filtered} AND (outcome IN ('ERROR','DELIVERY_ERROR') OR step='DELIVERY')
GROUP BY 1,2,5 ORDER BY 3 DESC LIMIT 200""")
dashboard = dict(uid="aof-play-diagnostics", title="Mirrorland · Google Play · "+t["title"],
                 tags=["Mirrorland", "mobile", "Google Play"], timezone="Europe/Moscow",
                 schemaVersion=41, refresh="15m", time={"from": "now-72h", "to": "now"},
                 panels=panels, templating=dict(list=[
                     variable("world", t["world"], {"ALL": "RU + EN", "RU": "RU", "EN": "EN"}, "EN"),
                     variable("outcome", t["result"]+" · "+t["attempts"],
                              {"ALL": t["any"], **{k: t[v] for k, v in outcomes.items()}}, "ALL")]))
print(json.dumps(dashboard, ensure_ascii=False, indent=2))
