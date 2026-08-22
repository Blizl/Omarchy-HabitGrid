#!/usr/bin/env python3
"""The github-contributions backend: parsing, caching, and failing politely.

Nothing here touches the network. The HTML fixture is a trimmed copy of the
real page, and the GraphQL cases are hand-built documents.
"""

from __future__ import annotations

import json
import os
import tempfile
import unittest

import support

import habitgrid_github as github

FIXTURE = os.path.join(support.FIXTURES_DIR, "github-contributions.html")


class ParseHtmlTest(unittest.TestCase):
    def setUp(self):
        with open(FIXTURE, encoding="utf-8") as handle:
            self.counts = github.parse_contributions_html(handle.read())

    def test_reads_every_day_in_the_calendar(self):
        self.assertEqual(
            {"2026-08-16": 0, "2026-08-17": 80, "2026-08-18": 1, "2026-08-19": 1204},
            self.counts,
        )

    def test_no_contributions_means_zero(self):
        self.assertEqual(0, self.counts["2026-08-16"])

    def test_the_singular_form_parses(self):
        self.assertEqual(1, self.counts["2026-08-18"])

    def test_thousands_separators_are_handled(self):
        self.assertEqual(1204, self.counts["2026-08-19"])

    def test_a_page_without_a_calendar_is_an_error(self):
        with self.assertRaises(github.GitHubError):
            github.parse_contributions_html("<html><body>Not found</body></html>")


class ParseGraphqlTest(unittest.TestCase):
    def build(self, days) -> dict:
        return {
            "data": {
                "user": {
                    "contributionsCollection": {
                        "contributionCalendar": {
                            "weeks": [{"contributionDays": days}]
                        }
                    }
                }
            }
        }

    def test_reads_the_calendar(self):
        document = self.build([
            {"date": "2026-08-20", "contributionCount": 3},
            {"date": "2026-08-21", "contributionCount": 0},
        ])
        self.assertEqual({"2026-08-20": 3, "2026-08-21": 0},
                         github.parse_graphql(document))

    def test_reports_githubs_own_error_message(self):
        with self.assertRaises(github.GitHubError) as caught:
            github.parse_graphql({"errors": [{"message": "Bad credentials"}]})
        self.assertIn("Bad credentials", str(caught.exception))

    def test_a_missing_user_is_an_error(self):
        with self.assertRaises(github.GitHubError):
            github.parse_graphql({"data": {"user": None}})

    def test_an_empty_calendar_is_an_error(self):
        with self.assertRaises(github.GitHubError):
            github.parse_graphql(self.build([]))

    def test_nonsense_is_an_error(self):
        with self.assertRaises(github.GitHubError):
            github.parse_graphql("not a document")


class CacheTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.mkdtemp(prefix="habitgrid-github-test.")
        self.path = os.path.join(self.directory, "cache.json")

    def test_round_trips_the_counts(self):
        github.write_cache(self.path, {"2026-08-21": 4})
        document = github.read_cache(self.path)
        self.assertEqual({"2026-08-21": 4}, document["counts"])
        self.assertIsInstance(document["fetchedAt"], int)

    def test_a_missing_cache_is_none(self):
        self.assertIsNone(github.read_cache(os.path.join(self.directory, "absent.json")))

    def test_a_corrupt_cache_is_none(self):
        with open(self.path, "w", encoding="utf-8") as handle:
            handle.write("{ not json")
        self.assertIsNone(github.read_cache(self.path))

    def test_a_cache_without_counts_is_none(self):
        with open(self.path, "w", encoding="utf-8") as handle:
            json.dump({"fetchedAt": 1}, handle)
        self.assertIsNone(github.read_cache(self.path))

    def test_freshness_expires(self):
        document = {"fetchedAt": 1000, "counts": {}}
        self.assertTrue(github.is_fresh(document, 300, now=1200))
        self.assertFalse(github.is_fresh(document, 300, now=1400))

    def test_a_cache_with_no_timestamp_is_never_fresh(self):
        self.assertFalse(github.is_fresh({"counts": {}}, 300))

    def test_the_path_is_per_user_and_safe(self):
        path = github.cache_path("some/../user", env={"HOME": "/home/me"})
        self.assertTrue(path.startswith("/home/me/.cache/habitgrid/"))
        self.assertNotIn("/", os.path.basename(path).replace("github-", "", 1).split(".json")[0])

    def test_the_path_follows_xdg(self):
        path = github.cache_path("octocat", env={"HOME": "/home/me", "XDG_CACHE_HOME": "/c"})
        self.assertEqual("/c/habitgrid/github-octocat.json", path)

    def test_each_year_gets_its_own_cache(self):
        rolling = github.cache_path("octocat", env={"XDG_CACHE_HOME": "/c"})
        year = github.cache_path("octocat", 2025, env={"XDG_CACHE_HOME": "/c"})
        self.assertEqual("/c/habitgrid/github-octocat.json", rolling)
        self.assertEqual("/c/habitgrid/github-octocat-2025.json", year)


class YearRangeTest(unittest.TestCase):
    def test_no_year_means_the_rolling_window(self):
        self.assertIsNone(github.year_range(None))

    def test_a_year_becomes_a_january_to_december_span(self):
        self.assertEqual(("2025-01-01", "2025-12-31"), github.year_range(2025))


if __name__ == "__main__":
    support.run()
