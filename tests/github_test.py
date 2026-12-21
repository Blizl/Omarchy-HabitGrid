#!/usr/bin/env python3
"""The github-contributions backend: parsing, caching, and failing politely.

Nothing here touches the network. The HTML fixture is a trimmed copy of the
real page, and the GraphQL cases are hand-built documents.
"""

from __future__ import annotations

import json
import os
import tempfile
import time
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


class FakeResponse:
    """A response that hands out `body` in fixed-size pieces, like a socket.

    `trickle` keeps it going forever, one byte at a time, which is the shape
    of the answer a socket timeout alone never rescues us from.
    """

    def __init__(self, body: bytes = b"", chunk: int = 8, trickle: bool = False):
        self.body = body
        self.chunk = chunk
        self.trickle = trickle
        self.offset = 0
        self.reads = 0

    def read(self, size: int = -1) -> bytes:
        self.reads += 1
        if self.trickle:
            return b"x" * max(1, min(size, 1))
        take = self.chunk if size is None or size < 0 else min(size, self.chunk)
        piece = self.body[self.offset:self.offset + take]
        self.offset += len(piece)
        return piece


class ReadCappedTest(unittest.TestCase):
    def test_reads_a_whole_body_that_fits(self):
        response = FakeResponse(b"a year of squares")
        self.assertEqual(b"a year of squares", github.read_capped(response, limit=1024))

    def test_a_body_over_the_limit_is_refused(self):
        response = FakeResponse(b"x" * 500)
        with self.assertRaises(github.GitHubError) as caught:
            github.read_capped(response, limit=100)
        self.assertIn("exceeded", str(caught.exception))

    def test_the_limit_is_enforced_while_reading_not_after(self):
        # 10 MB of body against a 1 KB limit must stop after a couple of
        # chunks rather than buffering the lot and checking at the end.
        response = FakeResponse(b"x" * (10 * 1024 * 1024), chunk=256)
        with self.assertRaises(github.GitHubError):
            github.read_capped(response, limit=1024)
        self.assertLess(response.reads, 16)

    def test_a_body_exactly_at_the_limit_is_kept(self):
        response = FakeResponse(b"x" * 100)
        self.assertEqual(b"x" * 100, github.read_capped(response, limit=100))

    def test_a_trickling_response_hits_the_deadline(self):
        response = FakeResponse(trickle=True)
        with self.assertRaises(github.GitHubError) as caught:
            # An already-expired deadline: no single read stalls, so only the
            # wall-clock ceiling can end this.
            github.read_capped(response, limit=github.MAX_RESPONSE_BYTES,
                               deadline=time.monotonic() - 1)
        self.assertIn("in time", str(caught.exception))


class CacheTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.mkdtemp(prefix="habitgrid-github-test.")
        self.path = os.path.join(self.directory, "cache.json")

    def test_an_oversized_cache_is_none(self):
        with open(self.path, "w", encoding="utf-8") as handle:
            json.dump({"fetchedAt": 1, "counts": {"2026-08-21": 4},
                       "padding": "x" * 4096}, handle)
        self.assertIsNone(github.read_cache(self.path, limit=1024))

    def test_a_cache_within_the_limit_still_reads(self):
        github.write_cache(self.path, {"2026-08-21": 4})
        document = github.read_cache(self.path, limit=github.MAX_CACHE_BYTES)
        self.assertEqual({"2026-08-21": 4}, document["counts"])

    def test_binary_junk_is_none(self):
        with open(self.path, "wb") as handle:
            handle.write(b"\xff\xfe\x00 not text")
        self.assertIsNone(github.read_cache(self.path))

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


class NoRedirectHandlerTest(unittest.TestCase):
    def test_refuses_redirect_on_credentialed_requests(self):
        import urllib.error
        import urllib.request

        handler = github._NoRedirectHandler()
        req = urllib.request.Request(github.GRAPHQL_URL, headers={"Authorization": "Bearer secret"})
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            handler.redirect_request(req, None, 302, "Found", {}, "https://evil.example/steal")
        self.assertEqual(302, ctx.exception.code)
        self.assertIn("refusing redirect", str(ctx.exception))


if __name__ == "__main__":
    support.run()
