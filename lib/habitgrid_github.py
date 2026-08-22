"""Reading a GitHub contribution calendar, for the github-contributions backend.

Two sources, same output shape ({"YYYY-MM-DD": count}):

* the public contributions fragment GitHub serves for every profile, which
  needs nothing but a username -- this is the default, because "type your
  handle" is the whole setup;
* the GraphQL API with a personal access token, which is the only way to see
  private contributions.

The parsing is kept here, away from the network and the filesystem, so the
tests can run it against a fixture with no GitHub account in sight.
"""

from __future__ import annotations

import json
import os
import re
import time
import urllib.error
import urllib.request

CONTRIBUTIONS_URL = "https://github.com/users/{username}/contributions"
GRAPHQL_URL = "https://api.github.com/graphql"

# GitHub answers a plain python-urllib agent with 403 often enough to matter.
USER_AGENT = "habitgrid/0.1 (+https://github.com/topics/omarchy)"

REQUEST_TIMEOUT_SECONDS = 10

# Never ask GitHub more often than this, however fast the panel polls.
DEFAULT_MIN_REFRESH_SECONDS = 300

# <td ... data-date="2026-08-21" ... id="contribution-day-component-5-52" ...>
DAY_RE = re.compile(
    r'<td[^>]*\bdata-date="(?P<date>\d{4}-\d{2}-\d{2})"[^>]*\bid="(?P<id>[^"]+)"[^>]*>'
)
# <tool-tip ... for="contribution-day-component-5-52" ...>7 contributions on ...</tool-tip>
TOOLTIP_RE = re.compile(r'<tool-tip[^>]*\bfor="(?P<id>[^"]+)"[^>]*>(?P<text>.*?)</tool-tip>', re.S)
# "7 contributions on August 21st." / "No contributions on August 17th."
COUNT_RE = re.compile(r"^\s*(?:(?P<count>\d[\d,]*)|No)\s+contributions?\b", re.I)

GRAPHQL_QUERY = (
    "query($login: String!, $from: DateTime, $to: DateTime) {"
    " user(login: $login) {"
    " contributionsCollection(from: $from, to: $to) {"
    " contributionCalendar { weeks { contributionDays { date contributionCount } } }"
    " } } }"
)


class GitHubError(Exception):
    """Something went wrong that the user can act on."""


# --------------------------------------------------------------------------
# Parsing
# --------------------------------------------------------------------------


def parse_contributions_html(html: str) -> dict[str, int]:
    """Day counts out of the public contributions fragment.

    The day cells carry the date and a 0-4 level but not the count; the count
    only exists in the tooltip that each cell points at, so the two have to be
    joined on the cell id.
    """
    tooltips = {match.group("id"): match.group("text") for match in TOOLTIP_RE.finditer(html)}

    counts: dict[str, int] = {}
    for match in DAY_RE.finditer(html):
        text = tooltips.get(match.group("id"))
        if text is None:
            continue  # a cell with no tooltip tells us nothing about its count
        counts[match.group("date")] = _count_from_tooltip(text)

    if not counts:
        raise GitHubError("GitHub returned a page with no contribution days in it")
    return counts


def _count_from_tooltip(text: str) -> int:
    match = COUNT_RE.match(_strip_tags(text).strip())
    if not match:
        return 0
    return int(match.group("count").replace(",", "")) if match.group("count") else 0


def _strip_tags(text: str) -> str:
    return re.sub(r"<[^>]*>", "", text)


def parse_graphql(document: dict) -> dict[str, int]:
    """Day counts out of a GraphQL contributionCalendar response."""
    if not isinstance(document, dict):
        raise GitHubError("GitHub returned something that is not a JSON object")

    errors = document.get("errors")
    if errors:
        message = ""
        if isinstance(errors, list) and errors and isinstance(errors[0], dict):
            message = str(errors[0].get("message", ""))
        raise GitHubError(message or "GitHub rejected the GraphQL query")

    try:
        weeks = (document["data"]["user"]["contributionsCollection"]
                 ["contributionCalendar"]["weeks"])
    except (KeyError, TypeError):
        raise GitHubError("no contribution calendar in GitHub's answer") from None

    counts: dict[str, int] = {}
    for week in weeks:
        for day in week.get("contributionDays", []):
            date = day.get("date")
            count = day.get("contributionCount")
            if isinstance(date, str) and isinstance(count, int):
                counts[date] = max(0, count)
    if not counts:
        raise GitHubError("GitHub returned an empty contribution calendar")
    return counts


# --------------------------------------------------------------------------
# Fetching
# --------------------------------------------------------------------------


def year_range(year: int | None) -> tuple[str, str] | None:
    """The from/to pair for a calendar year, or None for the rolling window."""
    if year is None:
        return None
    return f"{year:04d}-01-01", f"{year:04d}-12-31"


def fetch_public(username: str, year: int | None = None, opener=None) -> dict[str, int]:
    url = CONTRIBUTIONS_URL.format(username=_quote(username))
    span = year_range(year)
    if span:
        url += f"?from={span[0]}&to={span[1]}"
    request = urllib.request.Request(
        url, headers={"User-Agent": USER_AGENT, "Accept": "text/html"}
    )
    return parse_contributions_html(_read(request, username, opener))


def fetch_with_token(username: str, token: str, year: int | None = None,
                     opener=None) -> dict[str, int]:
    variables = {"login": username}
    span = year_range(year)
    if span:
        variables["from"] = f"{span[0]}T00:00:00Z"
        variables["to"] = f"{span[1]}T23:59:59Z"
    body = json.dumps({"query": GRAPHQL_QUERY, "variables": variables}).encode()
    request = urllib.request.Request(
        GRAPHQL_URL,
        data=body,
        headers={
            "User-Agent": USER_AGENT,
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
        },
    )
    return parse_graphql(json.loads(_read(request, username, opener)))


def _quote(value: str) -> str:
    from urllib.parse import quote

    return quote(value, safe="")


def _read(request, username: str, opener=None) -> str:
    """Perform the request, translating failures into readable messages."""
    open_url = opener or urllib.request.urlopen
    try:
        with open_url(request, timeout=REQUEST_TIMEOUT_SECONDS) as response:
            return response.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            raise GitHubError(f"no such GitHub user: {username}") from None
        if error.code in (401, 403):
            raise GitHubError(
                f"GitHub refused the request (HTTP {error.code}) -- "
                "a bad token, or you have hit the rate limit"
            ) from None
        raise GitHubError(f"GitHub returned HTTP {error.code}") from None
    except urllib.error.URLError as error:
        raise GitHubError(f"could not reach GitHub: {error.reason}") from None
    except TimeoutError:
        raise GitHubError("GitHub did not answer in time") from None


# --------------------------------------------------------------------------
# Cache
# --------------------------------------------------------------------------


def cache_path(username: str, year: int | None = None,
               env: dict[str, str] | None = None) -> str:
    env = os.environ if env is None else env
    home = env.get("HOME") or os.path.expanduser("~")
    cache_home = env.get("XDG_CACHE_HOME") or os.path.join(home, ".cache")
    safe = re.sub(r"[^A-Za-z0-9_.-]", "_", username) or "unknown"
    suffix = f"-{year:04d}" if year is not None else ""
    return os.path.join(cache_home, "habitgrid", f"github-{safe}{suffix}.json")


def read_cache(path: str) -> dict | None:
    try:
        with open(path, encoding="utf-8") as handle:
            document = json.load(handle)
    except (OSError, ValueError):
        return None
    if not isinstance(document, dict) or not isinstance(document.get("counts"), dict):
        return None
    return document


def write_cache(path: str, counts: dict[str, int]) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    document = {"fetchedAt": int(time.time()), "counts": counts}
    temporary = path + ".tmp"
    try:
        with open(temporary, "w", encoding="utf-8") as handle:
            json.dump(document, handle)
        os.replace(temporary, path)
    except OSError:
        # A cache we cannot write is a performance problem, not an error.
        try:
            os.unlink(temporary)
        except OSError:
            pass


def is_fresh(document: dict, min_refresh_seconds: int, now: float | None = None) -> bool:
    """True while the cache is young enough that we should not ask again."""
    now = time.time() if now is None else now
    fetched_at = document.get("fetchedAt")
    if not isinstance(fetched_at, (int, float)):
        return False
    return (now - fetched_at) < min_refresh_seconds
