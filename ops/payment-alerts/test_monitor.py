import unittest

import monitor
import rules


class MonitorRules(unittest.TestCase):
    def test_isolated_rollout(self):
        paused = monitor.group()
        self.assertNotEqual(paused["title"], rules.GROUP)
        self.assertEqual(len(paused["rules"]), 16)
        self.assertTrue(all(r["isPaused"] for r in paused["rules"]))
        self.assertEqual(len({r["uid"] for r in rules.group()["rules"] + paused["rules"]}), 41)
        for r in monitor.group(["EN"])["rules"]:
            self.assertEqual(r["isPaused"], r["labels"]["world"] != "EN")
            self.assertEqual(r["ruleGroup"], monitor.GROUP)
            self.assertEqual(r["notification_settings"]["receiver"], rules.RECEIVER)
            self.assertLess(len(r["annotations"]["runbook_url"]), 1900)
            self.assertIn(monitor.stream(r["labels"]["world"]), r["data"][0]["model"]["expr"])

    def test_world_specific_checks(self):
        for world, expected in (("EN", {"playmarket", "apple", "xsolla"}),
                                ("RU", {"playmarket", "apple", "xsolla", "rustore", "robokassa"})):
            probes = {r["labels"]["cause"][6:]: r for r in monitor.monitored_rules(world, False)
                      if r["labels"]["cause"].startswith("probe-")}
            self.assertEqual(set(probes), expected)
            for provider, r in probes.items():
                expr = r["data"][0]["model"]["expr"]
                self.assertIn("provider=" + provider + " result=ok", expr)
                self.assertIn("[11m]", expr)
                self.assertEqual(r["data"][1]["model"]["expression"], "$A < 1")

    def test_rate_separates_stages_and_providers(self):
        for world in rules.WORLDS:
            expr = monitor.spike(world)
            self.assertIn("offset 15m", expr)
            self.assertIn(">= 3", expr)
            self.assertIn(">= 0.30", expr)
            self.assertIn(">= 0.20", expr)
            self.assertIn(">= 10", expr)
            self.assertIn("sum by (payment_provider, payment_stage)", expr)

    def test_missing_data_is_not_a_confirmed_purchase(self):
        for r in monitor.group()["rules"]:
            if r["labels"]["cause"] == "delivery-overdue":
                self.assertEqual(r["labels"]["severity"], "P1")
                self.assertIn("kind=overdue ", r["data"][0]["model"]["expr"])
                self.assertEqual(r["data"][1]["model"]["expression"], "$A >= 1")
                self.assertIn("payment_provider", r["notification_settings"]["group_by"])


if __name__ == "__main__":
    unittest.main()
