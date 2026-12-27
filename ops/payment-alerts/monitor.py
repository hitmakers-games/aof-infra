"""Generate the separate group for servers emitting payment_monitor_v2."""
import argparse
import json

from rules import FOLDER, WORLDS, Signal, build_rule, explore

GROUP = "payments-monitor-v2"
PROVIDERS = {"RU": ("playmarket", "apple", "xsolla", "robokassa", "rustore"),
             "EN": ("playmarket", "apple", "xsolla")}
NAMES = {"playmarket": "Google Play", "apple": "Apple", "xsolla": "Xsolla",
         "robokassa": "Робокасса", "rustore": "RuStore"}


def stream(world):
    return '{env="' + WORLDS[world] + '",service="tomcat"}'


def count(world, marker, minutes):
    return (f'sum(count_over_time({stream(world)} |= "payment_monitor_v2 kind={marker}" '
            f'[{minutes}m])) or vector(0)')


def attempts(world, failed=False, previous=False):
    match = ' |= "result=failed"' if failed else ''
    offset = ' offset 15m' if previous else ''
    return (f'sum by (payment_provider, payment_stage) (count_over_time({stream(world)} '
            f'|= "payment_monitor_v2 kind=attempt "{match} '
            '| regexp `provider=(?P<payment_provider>[a-z]+) stage=(?P<payment_stage>PREPARE|DELIVERY) ` '
            f'| __error__="" | payment_provider!="" [15m]{offset}))')


def spike(world):
    # Missing failure series in an otherwise busy prior window means zero errors.
    failed = attempts(world, failed=True)
    total = attempts(world)
    prior = attempts(world, previous=True)
    prior_failed = attempts(world, failed=True, previous=True)
    share = f'({failed} / {total})'
    baseline = f'(({prior_failed} or ({prior} * 0)) / ({prior} >= 10))'
    return (f'(({failed} >= 3) and (({share} >= 0.30) or '
            f'(({share} - {baseline}) >= 0.20))) or vector(0)')


def monitored_rules(world, active):
    def make(key, level, summary, query, minutes, condition="$A >= 1"):
        return build_rule(world, Signal(key, level, summary, "", minutes=minutes),
                          query, condition, GROUP, active)

    for provider in PROVIDERS[world]:
        yield make(f"probe-{provider}", "P2",
                   f"{NAMES[provider]} · Нет успешной фоновой проверки 11 минут. Проверить доступ и работу задания.",
                   count(world, f"probe provider={provider} result=ok", 11), 11, "$A < 1")
    yield make("watch-missing", "P2", "Нет сверки оплат с выдачей за 4 минуты. Проверить сервер и БД.",
               count(world, "reconciled", 4), 4, "$A < 1")
    yield make("watch-error", "P1", "Ошибка записи подтверждения или сверки. Проверить БД и вручную сверить оплаты.",
               count(world, "error ", 5), 5)
    overdue = (f'sum by (payment_provider) (count_over_time({stream(world)} '
               '|= "payment_monitor_v2 kind=overdue " | regexp `provider=(?P<payment_provider>[a-z]+) ` '
               '| __error__="" | payment_provider!="" [3m])) or vector(0)')
    unpaid = make("delivery-overdue", "P1",
                  "{{ $labels.payment_provider }} · Оплата подтверждена более 5 минут назад. Проверить выдачу и возвраты.",
                  overdue, 3)
    unpaid["notification_settings"]["group_by"].append("payment_provider")
    yield unpaid
    surge = make("failure-rate", "P2",
                 "{{ $labels.payment_provider }} · {{ $labels.payment_stage }} · Высокая доля технических отказов за 15 минут.",
                 spike(world), 30)
    surge["notification_settings"]["group_by"].extend(["payment_provider", "payment_stage"])
    surge["annotations"]["runbook_url"] = explore(attempts(world, failed=True))
    yield surge


def group(enabled=()):
    return {"title": GROUP, "folderUid": FOLDER, "interval": 60,
            "rules": [r for world in WORLDS for r in monitored_rules(world, world in enabled)]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--enabled", choices=WORLDS, nargs="+", default=[])
    print(json.dumps(group(parser.parse_args().enabled), ensure_ascii=False, indent=2))
