import json
from pathlib import Path
import re
import unittest
from urllib.parse import parse_qs, urlparse

from rules import GROUP, LOKI, RECEIVER, SIGNALS, WORLDS, group


def matches(line, world="EN"):
    return {s.key for s in SIGNALS if world in s.worlds and s.pattern
            and re.search(s.pattern, line) and not (s.exclude and re.search(s.exclude, line))}


class PaymentAlerts(unittest.TestCase):
    def test_incident(self):
        for line in [
            "Play Developer API service account is not set",
            "Play service account JSON could not be read",
            "Play Developer API is not configured",
            "Play recovery deferred: reason=Play verification unavailable",
        ]:
            for world in WORLDS:
                self.assertEqual(matches(line, world), {"play-config"})
        for r in group()["rules"]:
            if r["labels"]["cause"] in {"play-config", "rustore-config", "rustore-refund"}:
                self.assertEqual(r["keep_firing_for"], "65m")

    def test_expected_rejections(self):
        for line in [
            "Play purchase rejected: status=400, reason=Play test purchase on production",
            "Play purchase rejected: status=400, reason=Play order pending or cancelled",
            "Play purchase rejected: status=400, reason=Play API HTTP 404",
            "App Store Server API key is not set",
            "Apple purchase rejected: status=400, reason=App Store Server API did not confirm transaction",
            "Apple Production HTTP 401", "Apple payment refunded before delivery",
            "Store refund recorded, status=REFUNDED", "XSOLLA order cancelled",
            "Robokassa rejected status=401 reason=invalid result signature",
            "RuStore invoice rejected", "HTTP 400", "HTTP 503",
        ]:
            for world in WORLDS:
                self.assertEqual(matches(line, world), set())

    def test_stages_and_routing(self):
        cases = {
            "Play recovery deferred: reason=Play API HTTP 503": "play-verify",
            "Play recovery deferred: reason=Play consumption not confirmed": "play-consume",
            "Play voided-purchase pull failed: Play API HTTP 403": "play-access",
            "Play voided-purchase pull failed: Play OAuth request failed": "play-access",
            "Play voided-purchase pull failed: Play API request failed": "play-sync",
            "Play delivery incomplete": "play-delivery",
            "Incomplete Apple delivery": "apple-delivery",
            "Apple refund recorded without a player": "apple-refund",
            "Xsolla Play token request failed for order=": "xsolla-prepare",
            "Xsolla Play checkout unavailable: incomplete or conflicting project settings": "xsolla-config",
            "Robokassa delivery failed type=": "robokassa-delivery",
            "Robokassa rejected status=503 reason=missing shop credentials": "robokassa-config",
            "RuStore Public API key is not configured": "rustore-config",
            "RuStore invoice was not confirmed": "rustore-api",
            "RuStore refund pull failed": "rustore-refund",
        }
        for line, cause in cases.items():
            for world in WORLDS:
                skip = (world == "RU" and cause.startswith("xsolla")
                        or world == "EN" and cause.startswith(("robokassa", "rustore")))
                self.assertEqual(matches(line, world), set() if skip else {cause})

    def test_rustore_verification_window_is_independent_of_refunds(self):
        rules = {r["uid"]: r for r in group(True)["rules"]}
        for key, minutes, minimum in [("api", 15, 3), ("refund", 5, 1)]:
            self.assertNotIn("pay-en-rustore-" + key, rules)
            a, b = rules["pay-ru-rustore-" + key]["data"]
            self.assertIn(f"[{minutes}m]", a["model"]["expr"])
            self.assertEqual(a["relativeTimeRange"]["from"], minutes * 60)
            self.assertEqual(b["model"]["expression"], f"$A >= {minimum}")

    def test_payload_and_diagnostics(self):
        payload = group()
        self.assertEqual(payload["title"], GROUP)
        self.assertEqual(payload["interval"], 60)
        rules = payload["rules"]
        self.assertEqual(len({r["uid"] for r in rules}), 25)
        self.assertTrue(all(not r["isPaused"] for r in group(True)["rules"]))
        for r in rules:
            self.assertTrue(r["isPaused"])
            self.assertEqual(r["ruleGroup"], GROUP)
            self.assertEqual(r["notification_settings"]["receiver"], RECEIVER)
            self.assertEqual(r["execErrState"], "Error")
            world = r["labels"]["world"]
            a, b = r["data"]
            expr = a["model"]["expr"]
            self.assertIn('{env="' + WORLDS[world] + '",service="tomcat"}', expr)
            self.assertTrue(expr.endswith("or vector(0)"))
            self.assertEqual(a["datasourceUid"], LOKI)
            expected = {"telemetry": "$A < 1", "play-consume": "$A >= 2", "rustore-api": "$A >= 3"}
            self.assertEqual(b["model"]["expression"], expected.get(r["labels"]["cause"], "$A >= 1"))
            link = urlparse(r["annotations"]["runbook_url"])
            self.assertEqual(link.hostname, "grafana.k8s.zazer.fun")
            pane = json.loads(parse_qs(link.query)["panes"][0])["p"]
            self.assertEqual(pane["queries"][0]["expr"], expr)
            self.assertLess(len(link.geturl()), 2000)

    def test_template_uses_only_fixed_fields(self):
        template = Path(__file__).with_name("telegram.tmpl").read_text()
        fields = set(re.findall(r"\s(\.[A-Za-z_.]+)", template))
        self.assertEqual(fields, {".Status", ".CommonLabels.alertname", ".CommonLabels.world",
                                  ".CommonLabels.severity", ".CommonLabels.cause",
                                  ".CommonAnnotations.summary", ".CommonAnnotations.runbook_url"})


if __name__ == "__main__":
    unittest.main()
