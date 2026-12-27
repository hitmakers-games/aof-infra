"""Generate one Grafana provisioning API group. No network or credentials."""
import argparse
import json
from dataclasses import dataclass
from urllib.parse import urlencode

FOLDER = "mirrorland-payments"
GROUP = "payments-prod"
RECEIVER = "mirrorland-payments-telegram"
LOKI = "P8E80F9AEF21F6940"
WORLDS = {"RU": "prod", "EN": "prod-en"}


@dataclass(frozen=True)
class Signal:
    key: str
    level: str
    summary: str
    pattern: str
    worlds: tuple = ("RU", "EN")
    minutes: int = 5
    minimum: int = 1
    hold: str = "0s"
    exclude: str = ""


# Reasons are server constants in aof-back. Never extract labels from the line.
SIGNALS = (
    Signal("play-config", "P1", "Google Play не настроен. Проверить окружение Tomcat и загрузку ключа.",
           "Play Developer API service account is not set|Play service account JSON could not be read|"
           "Play Developer API is not configured|Play recovery deferred: reason=Play verification unavailable|"
           "Play purchase rejected: status=400, reason=Developer API service account is not configured",
           hold="65m"),  # StoreRefundJob repeats at :15 even without customers.
    Signal("play-access", "P1", "Google Play не авторизует запрос. Проверить доступ к API.",
           "(Play recovery deferred: reason=|Play voided-purchase pull failed: )"
           "(Play OAuth request failed|Play API HTTP (401|403))"),
    Signal("play-verify", "P2", "Google Play не смог проверить покупку или подготовить заказ.",
           "Play recovery deferred: reason=(Play API HTTP (408|409|429|5[0-9]{2})|Play API request failed|"
           "(Empty|Invalid) Play API response)|Play purchase rejected: status=503, reason=Purchase policy unavailable|"
           "Play purchase rejected: status=400, reason=Developer API request failed"),
    Signal("play-consume", "P2", "Google Play не подтвердил consume после выдачи. Проверить повторы.",
           "Play recovery deferred: reason=Play consumption not confirmed", minutes=10, minimum=2),
    Signal("play-delivery", "P1", "Возможен сбой выдачи Google Play. Сверить платёж и начисление.",
           "Play delivery incomplete|Play purchase rejected: status=400, reason=Unknown Play payment"),
    Signal("apple-delivery", "P1", "Возможен сбой выдачи Apple. Сверить платёж и начисление.",
           "Incomplete Apple delivery|Apple purchase rejected: status=400, reason="
           "(Missing Apple payment|Apple checkout player missing or deleted)"),
    Signal("play-sync", "P2", "Проверить синхронизацию возвратов и уведомлений Google Play.",
           "Play voided-purchase pull failed: |Play RTDN processing failed, awaiting redelivery|"
           "Store refund recorded without a player",
           exclude="Play voided-purchase pull failed: (Play OAuth request failed|Play API HTTP (401|403))"),
    Signal("apple-refund", "P2", "Проверить привязку возврата Apple и списание награды.",
           "Apple refund recorded without a player|Apple refund for unknown transactionId"),
    Signal("xsolla-config", "P1", "Запрошенная оплата через Xsolla недоступна. Проверить настройки проекта.",
           "Xsolla Play checkout unavailable:", worlds=("EN",)),
    Signal("xsolla-prepare", "P2", "Не удалось подготовить оплату Xsolla. Проверить ответ провайдера.",
           "Xsolla Play token request failed for order=", worlds=("EN",)),
    Signal("robokassa-config", "P1", "Робокасса недоступна. Проверить настройки магазина.",
           "Robokassa rejected status=503 reason=missing shop credentials", worlds=("RU",)),
    Signal("robokassa-delivery", "P1", "Ошибка обработки платежа Робокассы. Сверить выдачу.",
           "Robokassa delivery failed type=", worlds=("RU",)),
    Signal("rustore-config", "P1", "RuStore не настроен. Проверить доступ к Public API.",
           "RuStore Public API key is not (set|configured)|RuStore purchase refused: Public API key is not configured",
           worlds=("RU",), hold="65m"),
    Signal("rustore-api", "P2", "За 15 минут получено минимум 3 ошибки проверки покупок RuStore.",
           "RuStore invoice was not confirmed", worlds=("RU",), minutes=15, minimum=3),
    Signal("rustore-refund", "P2", "Сбой обработки возвратов RuStore. Проверить часовой опрос и списание наград.",
           "RuStore refund pull failed|RuStore refund recorded without a player", worlds=("RU",), hold="65m"),
    Signal("telemetry", "P2", "Нет логов Tomcat за 10 минут. Проверить сервер, Alloy и Loki.",
           "", minutes=10),
)


def expression(world, signal):
    stream = '{env="' + WORLDS[world] + '",service="tomcat"}'
    if signal.pattern:
        stream += ' |~ `' + signal.pattern + '`'
    if signal.exclude:
        stream += ' !~ `' + signal.exclude + '`'
    return f"sum(count_over_time({stream} [{signal.minutes}m])) or vector(0)"


def explore(expr):
    pane = {"datasource": LOKI, "queries": [{"refId": "A", "expr": expr,
            "datasource": {"type": "loki", "uid": LOKI}, "queryType": "range"}],
            "range": {"from": "now-3h", "to": "now"}}
    return "https://grafana.k8s.zazer.fun/explore?" + urlencode({
        "schemaVersion": 1, "panes": json.dumps({"p": pane}, separators=(",", ":"))})


def query(ref, uid, kind, seconds, **model):
    return {"refId": ref, "datasourceUid": uid, "queryType": "",
            "relativeTimeRange": {"from": seconds, "to": 0},
            "model": {"refId": ref, "datasource": {"type": kind, "uid": uid}, **model}}


def rule(world, signal, active=False):
    expr = expression(world, signal)
    check = "$A < 1" if signal.key == "telemetry" else f"$A >= {signal.minimum}"
    return build_rule(world, signal, expr, check, GROUP, active)


def build_rule(world, signal, expr, check, group_name, active=False):
    return {
        "uid": f"pay-{world.lower()}-{signal.key}", "title": f"Payments {world} {signal.key}",
        "folderUID": FOLDER, "ruleGroup": group_name, "isPaused": not active,
        "condition": "B", "for": "0s", "keep_firing_for": signal.hold,
        "noDataState": "NoData", "execErrState": "Error",
        "data": [
            query("A", LOKI, "loki", signal.minutes * 60, expr=expr, queryType="instant", instant=True),
            query("B", "__expr__", "__expr__", 0, expression=check, type="math"),
        ],
        "labels": {"world": world, "severity": signal.level, "cause": signal.key, "team": "payments"},
        "annotations": {"summary": signal.summary, "runbook_url": explore(expr)},
        "notification_settings": {
            "receiver": RECEIVER, "group_by": ["grafana_folder", "alertname", "world", "cause"],
            "group_wait": "15s", "group_interval": "5m", "repeat_interval": "4h",
        },
    }


def group(active=False):
    return {"title": GROUP, "folderUid": FOLDER, "interval": 60,
            "rules": [rule(world, signal, active) for signal in SIGNALS for world in signal.worlds]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--active", action="store_true", help="Render unpaused rules locally")
    print(json.dumps(group(parser.parse_args().active), ensure_ascii=False, indent=2))
