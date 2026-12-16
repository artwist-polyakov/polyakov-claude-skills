#!/usr/bin/env python3
"""Проверка пересечений ключей и минус-фраз без доступа к Директу."""

import io
import json
import sys
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(SCRIPTS), str(SCRIPTS / "lib")]

import keywords_write as command


def keyword(number: int, group: int, text: str, state: str = "ON") -> dict:
    return {"Id": number, "CampaignId": 101, "AdGroupId": group,
            "Keyword": text, "State": state, "Status": "ACCEPTED"}


class FakeClient:
    def __init__(self) -> None:
        self.data = {
            "campaigns": [{
                "Id": 101, "State": "ON", "Type": "UNIFIED_CAMPAIGN",
                "NegativeKeywords": {"Items": ["ремонт"]},
                "UnifiedCampaign": {"NegativeKeywordSharedSetIds": {"Items": [301]}},
            }],
            "adgroups": [
                {"Id": 201, "CampaignId": 101, "Name": "Сервис",
                 "NegativeKeywords": {"Items": ["ремонт", "монтаж"]},
                 "NegativeKeywordSharedSetIds": {"Items": [302]}},
                {"Id": 202, "CampaignId": 101, "Name": "Продажа"},
            ],
            "negativekeywordsharedsets": [
                {"Id": 301, "NegativeKeywords": ["ремонт", "купить"]},
                {"Id": 302, "NegativeKeywords": ["ремонт", "замена"]},
            ],
            "keywords": [
                keyword(1, 201, "ремонт фильтра"),
                keyword(2, 201, "срочный ремонт"),
                keyword(3, 201, "---autotargeting"),
                keyword(4, 202, "купить фильтр -ремонт"),
                keyword(5, 202, "монтаж замена фильтра"),
                keyword(6, 202, "ремонт техники", "SUSPENDED"),
                keyword(7, 202, "ремонт насоса", "OFF"),
                keyword(8, 202, "---autotargeting", "SUSPENDED"),
            ],
        }

    def get_all(self, service: str, params: dict, **kwargs: object) -> list[dict]:
        criteria = params.get("SelectionCriteria", {})
        return [row for row in self.data[service]
                if all(row.get(key[:-1]) in values for key, values in criteria.items())]


class NegativeConflictsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.client = FakeClient()

    def check_scope(self, option: str, identifier: int) -> dict:
        args = command.build_parser().parse_args(
            ["--json", "negative", "conflicts", option, str(identifier)])
        output = io.StringIO()
        with (patch.object(command.Client, "from_env", return_value=self.client),
              patch.object(command.Accounts, "load"),
              patch.object(command, "resolve_account", return_value="offline"),
              redirect_stdout(output)):
            self.assertEqual(command.run(args), 0)
        return json.loads(output.getvalue())

    def test_campaign_groups_matches_by_negative_and_preserves_sources(self) -> None:
        result = self.check_scope("--campaign", 101)
        self.assertEqual(result["campaign_id"], 101)
        self.assertEqual(result["groups_checked"], 2)
        self.assertEqual(result["keywords_checked"], 4)
        self.assertCountEqual([(row["group_id"], row["negative"]) for row in result["conflicts"]],
                              [(201, "ремонт"), (202, "купить")])
        repair = next(row for row in result["conflicts"] if row["group_id"] == 201)
        self.assertEqual(repair["group_name"], "Сервис")
        self.assertIs(repair["autotargeting"], True)
        self.assertCountEqual(repair["keywords"], [{"id": 1, "text": "ремонт фильтра"},
                                                   {"id": 2, "text": "срочный ремонт"}])
        self.assertEqual(len(repair["sources"]), 4)
        for identifier in (101, 201, 301, 302):
            self.assertTrue(any(str(identifier) in source for source in repair["sources"]))

    def test_group_ignores_neighbor_negatives_inactive_keys_and_minus_words(self) -> None:
        result = self.check_scope("--group", 202)
        self.assertEqual(result["groups_checked"], 1)
        self.assertEqual(result["keywords_checked"], 2)
        conflict, = result["conflicts"]
        self.assertEqual((conflict["group_id"], conflict["negative"]), (202, "купить"))
        self.assertIn("301", conflict["sources"][0])
        self.assertIs(conflict["autotargeting"], False)
        self.assertEqual(conflict["keywords"], [{"id": 4, "text": "купить фильтр -ремонт"}])

    def test_missing_group_set_fails_instead_of_reporting_partial_results(self) -> None:
        self.client.data["negativekeywordsharedsets"].pop()
        with self.assertRaisesRegex(command.DirectFailure, "302"):
            self.check_scope("--campaign", 101)

    def test_operators_require_length_order_and_exact_word_form(self) -> None:
        self.client.data["campaigns"][0]["NegativeKeywords"] = {
            "Items": ['"цена фильтра"', "[москва казань]", "!печь", "+для", "новый дом"]}
        self.client.data["keywords"] = [
            keyword(1, 202, "цена нового фильтра"),
            keyword(2, 202, "казань москва"),
            keyword(3, 202, "москва самара казань"),
            keyword(4, 202, "печи дом"),
            keyword(5, 202, "фильтра цена"),
            keyword(6, 202, "рейс москва казань"),
            keyword(7, 202, "печь +для бани"),
            keyword(8, 202, "дом новый недорого"),
        ]
        rows = self.check_scope("--group", 202)["conflicts"]
        self.assertEqual({r["negative"]: [k["id"] for k in r["keywords"]] for r in rows},
                         {'"цена фильтра"': [5], "[москва казань]": [6],
                          "!печь": [7], "+для": [7], "новый дом": [8]})

    def test_conflicts_rejects_apply_before_api(self) -> None:
        args = command.build_parser().parse_args(
            ["--apply", "negative", "conflicts", "--campaign", "101"])
        with patch.object(command.Client, "from_env") as connect:
            with self.assertRaisesRegex(command.DirectFailure, "--apply"):
                command.run(args)
            connect.assert_not_called()


class MergeNegativesTests(unittest.TestCase):
    def test_add_preserves_existing_operators_and_duplicates(self) -> None:
        original = ["!кабинет", "кабинет", "кабинет"]
        current = original.copy()
        result = command.merged(current, ["вход", "Вход", "кабинет"], "add")
        self.assertEqual(current, original)
        self.assertEqual(result, [*original, "вход"])
        self.assertEqual(command.merged(result, ["вход"], "add"), result)

    def test_operators_are_part_of_the_rule(self) -> None:
        rules = ["!кабинет", "кабинет", '"кабинет"', "+как", "!как", "как"]
        self.assertEqual(command.merged(rules[:1], rules[1:], "add"), rules)
        self.assertEqual(command.merged([], rules * 2, "replace"), rules)
        self.assertEqual(command.merged(rules, ["кабинет", "!как"], "remove"),
                         ["!кабинет", '"кабинет"', "+как", "как"])

    def test_remove_keeps_unrelated_duplicates_and_normalizes_spelling(self) -> None:
        self.assertEqual(command.merged(["!чертеж", "чертеж", "вход", "вход"],
                                        [" ЧЕРТЁЖ "], "remove"),
                         ["!чертеж", "вход", "вход"])


class FromReportTests(unittest.TestCase):
    def setUp(self) -> None:
        self.client = FakeClient()
        self.client.data["campaigns"][0]["NegativeKeywords"]["Items"].append('"цена фильтра"')
        self.rows = ("CampaignId\tAdGroupId\tQuery\tImpressions\tClicks\tCost\t"
                     "Conversions_1_AUTO\tConversions_2_AUTO\n")
        self.output = io.StringIO()

    def report(self, *options: str) -> tuple | None:
        accounts = SimpleNamespace(by_login=lambda _: SimpleNamespace(currency="RUB"))
        with TemporaryDirectory() as tmp, redirect_stderr(self.output):
            path = Path(tmp) / "report.tsv"
            path.write_text(self.rows, encoding="utf-8")
            args = command.build_parser().parse_args(
                ["negative", "from-report", "--report", str(path), *options])
            return command.from_report(self.client, "offline", accounts, args)

    def test_paid_matches_visible_once_and_never_writable(self) -> None:
        self.rows += ("101\t201\tцена нового фильтра\t5\t2\t80000000\t0\t0\n"
                      "101\t201\tремонт фильтра\t4\t1\t49000000\t0\t0\n")
        self.assertIsNone(self.report("--group", "201", "--min-clicks", "20"))
        output = self.output.getvalue()
        self.assertIn("Проверить минус · запросов 2, показов 9, кликов 3, расход 129,00 RUB", output)
        self.assertIn("цена нового фильтра", output)
        self.assertIn('"цена фильтра"', output)
        self.assertIn("кавычки", output)
        self.assertIn("набор 302", output)
        for query in ("цена нового фильтра", "ремонт фильтра"):
            with self.assertRaisesRegex(command.DirectFailure, "Проверить минус"):
                self.report("--campaign", "101", "--phrase", query, "--apply")

    def test_group_rules_do_not_spread_to_siblings_and_goals_are_not_summed(self) -> None:
        self.rows += ("101\t201\tзамена насоса\t4\t1\t20\t--\t0\n"
                      "101\t202\tзамена фильтра\t2\t1\t25\t0\t0\n"
                      "101\t202\tзамена фильтра\t3\t1\t35\t0\t0\n"
                      "101\t201\tфильтр\t5\t3\t50\t0\t0\n"
                      "101\t202\tфильтр\t3\t1\t35\t0\t0.5\n"
                      "101\t201\tнасос\t4\t4\t60\t--\t0\n"
                      "101\t201\tредкий запрос\t4\t1\t80\t0\t0\n")
        _, operations = self.report("--campaign", "101", "--min-clicks", "2",
                                    "--min-cost", "60", "--money-in-currency",
                                    "--phrase", "замена фильтра")
        self.assertEqual(operations[0].items[0]["NegativeKeywords"]["Items"],
                         ["ремонт", '"цена фильтра"', "замена фильтра"])
        output = self.output.getvalue()
        self.assertIn("замена насоса", output)
        self.assertIn("Кандидаты без конверсий · запросов 1, показов 5, кликов 2, расход 60,00 RUB", output)

    def test_invalid_metrics_in_match_cannot_disappear(self) -> None:
        self.rows += "101\t201\tремонт фильтра\t7\t2\t100\t0\tошибка\n"
        with self.assertRaisesRegex(command.DirectFailure, "Conversions_2_AUTO"):
            self.report("--group", "201")

    def test_issue_202_coverage_is_independent_of_candidate_thresholds(self) -> None:
        # Распределение показов условное, итоги и запросы из #202.
        queries = [
            ("вордстат", 6), ("яндекс бизнес личный кабинет", 5),
            ("яндекс маркет вход продавца", 3), ("яндекс метрика вход", 3),
            ("определите последовательность действий", 1),
            ("вордстат операторы яндекс", 2), ("вордстат официальный сайт", 1),
            ("яндекс вордстат 2026", 1), ("яндекс бизнес зайти в кабинет", 1),
            ("яндекс директ личный кабинет", 1), ("яндекс реклама личный кабинет", 1),
            ("яндекс рекламный кабинет", 1), ("кабинет рся", 1), ("яндекс директ вход", 1),
        ]
        rows = [{"Query": query, "Impressions": str(count), "Clicks": "0", "Cost": "0",
                 "Conversions": "0"} for query, count in queries]
        narrow = [f'"{query}"' for query, _ in queries[:4]] + [queries[4][0]]
        broad = ["вордстат", "кабинет", "вход", "последовательность"]
        for rules, total, impressions in ((narrow, 5, 18), (broad, 14, 28),
                                          (broad + ['"яндекс метрика вход"'], 14, 28)):
            with self.subTest(rules=rules):
                candidates, _, coverage = command.suggest_negatives(
                    rows, columns=["Conversions"], common={}, local={}, selected=rules, min_clicks=20)
                self.assertEqual(candidates, [])
                self.assertEqual(len(coverage), total)
                self.assertEqual(sum(row["Impressions"] for row in coverage), impressions)

    def test_selected_phrases_show_additional_queries_once_before_thresholds(self) -> None:
        self.rows += ("101\t201\tкабинет\t30\t20\t50000000\t0\t0\n"
                      "101\t201\tвход\t25\t20\t50000000\t0\t0\n"
                      "101\t201\tвход в кабинет\t4\t0\t0\t0\t0\n"
                      "101\t202\tвход в кабинет\t2\t1\t1000000\t--\t0.5\n"
                      "101\t201\tкабинет рся\t3\t0\t0\t0\t0\n")
        self.rows += "".join(f"101\t201\tпример {i}\t1\t0\t0\t0\t0\n" for i in range(200))
        self.rows += ("101\t201\tнастроить рекламный кабинет\t2\t1\t2000000\t1\t0\n"
                      "102\t203\tчужой кабинет\t3\t1\t1000000\t1\t0\n")
        _, operations = self.report("--campaign", "101", "--min-clicks", "20", "--min-cost", "40",
                                    "--phrase", "вход", "--phrase", "кабинет")
        self.assertEqual(operations[0].items[0]["NegativeKeywords"]["Items"],
                         ["ремонт", '"цена фильтра"', "вход", "кабинет"])
        output = self.output.getvalue()
        self.assertIn("Всего по выбранным минусам · запросов 5, показов 66, кликов 42, "
                      "расход 103,00 RUB", output)
        self.assertIn("Дополнительные совпадения · запросов 3, показов 11, кликов 2, "
                      "расход 3,00 RUB", output)
        self.assertIn("вход в кабинет · показов 6", output)
        self.assertIn("«вход», «кабинет»", output)
        self.assertIn("группа 202", output)
        self.assertIn("Conversions_1_AUTO — нет данных", output)
        self.assertIn("Conversions_2_AUTO — есть конверсии", output)
        self.assertIn("настроить рекламный кабинет", output)
        self.assertIn("Conversions_1_AUTO — есть конверсии", output)
        self.assertIn("кабинет рся", output)
        self.assertNotIn("чужой кабинет", output)

    def test_preview_respects_group_operators_and_warns_about_word_forms(self) -> None:
        self.rows += ('101\t201\t"""вордстат"""\t2\t2\t1000000\t0\t0\n'
                      "101\t201\tвордстат сайт\t3\t1\t1000000\t1\t0\n"
                      "101\t201\tкабинет\t2\t2\t1000000\t0\t0\n"
                      "101\t201\tзаказать аудит рекламного кабинета\t2\t1\t1000000\t1\t0\n"
                      "101\t202\tкабинет рся\t3\t1\t1000000\t1\t0\n")
        self.report("--group", "201", "--phrase", '"вордстат"', "--phrase", "кабинет")
        self.assertIn("Дополнительные совпадения · запросов 0", self.output.getvalue())
        self.assertIn("словоформ", self.output.getvalue())

    def test_generalized_phrase_cannot_bypass_candidate_selection(self) -> None:
        self.rows += ("101\t201\tяндекс метрика вход\t4\t1\t1000000\t0\t0\n"
                      "101\t201\tкабинет\t2\t1\t1000000\t--\t0\n")
        for phrase in ("вход", "кабинет"):
            with (self.subTest(phrase=phrase),
                  self.assertRaisesRegex(command.DirectFailure, "среди предложенных нет")):
                self.report("--campaign", "101", "--phrase", phrase, "--apply")

    def test_existing_quoted_negative_does_not_hide_queries_without_clicks(self) -> None:
        self.client.data["campaigns"][0]["NegativeKeywords"]["Items"].append('"вордстат"')
        self.rows += ("101\t201\tсайт\t30\t21\t1000000\t0\t0\n"
                      "101\t201\tвордстат официальный сайт\t2\t0\t0\t--\t0\n")
        self.report("--campaign", "101", "--phrase", "сайт", "--min-clicks", "20")
        output = self.output.getvalue()
        self.assertIn("Дополнительные совпадения · запросов 1, показов 2", output)
        self.assertIn("вордстат официальный сайт", output)
        self.assertIn("кавычки фиксируют число слов", output)
        self.assertIn("Conversions_1_AUTO — нет данных", output)

    def test_group_match_shows_its_share_of_campaign_traffic(self) -> None:
        self.rows += ("101\t201\tмонтаж насоса\t2\t1\t5000000\t0\t0\n"
                      "101\t202\tмонтаж насоса\t4\t3\t15000000\t0\t0\n")
        self.report("--campaign", "101")
        output = self.output.getvalue()
        self.assertIn("монтаж насоса · показов 6, кликов 4, расход 20,00 RUB", output)
        self.assertIn("группа 201", output)
        self.assertIn("в этой группе кликов 1, расход 5,00", output)
        self.assertNotIn("группа 202", output)

    def test_campaign_only_report_warns_about_scope(self) -> None:
        self.rows = self.rows.replace("AdGroupId\t", "")
        self.rows += "101\tремонт фильтра\t7\t2\t100\t0\t0\n"
        self.report("--campaign", "101")
        self.assertIn("Без AdGroupId", self.output.getvalue())
        self.assertIn("Проверить минус", self.output.getvalue())

    def test_revenue_or_conversions_never_implied_by_review(self) -> None:
        self.rows += ("101\t201\tремонт фильтра\t3\t1\t0\t1\t0\n"
                      "101\t201\tремонт крана\t4\t0\t5000000\t--\t0\n")
        self.report("--group", "201", "--min-cost", "100")
        self.assertIn("Проверить минус · запросов 2, показов 7, кликов 1, расход 5,00 RUB",
                      self.output.getvalue())
        self.assertIn("Кандидаты без конверсий · запросов 0", self.output.getvalue())


if __name__ == "__main__":
    unittest.main()
