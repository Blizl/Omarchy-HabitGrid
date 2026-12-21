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

# Per-socket-operation timeout. This alone does not bound a response: a peer
# that keeps trickling bytes resets it on every chunk, so the two limits below
# are what actually cap the work a remote answer can cause.
REQUEST_TIMEOUT_SECONDS = 10

# Wall-clock ceiling for one request, from the moment the response opens. A
# trickling or endless body hits this even though no single read ever stalls
# long enough to time out.
TOTAL_DEADLINE_SECONDS = 20

# Hard ceiling on a response body. A year of contributions is on the order of
# 100 KB of HTML and far less as GraphQL JSON, so this is ample headroom while
# still refusing to buffer an unbounded stream into memory.
MAX_RESPONSE_BYTES = 4 * 1024 * 1024

# How much is pulled off the socket at a time while enforcing the two limits.
READ_CHUNK_BYTES = 64 * 1024

# Ceiling on the on-disk cache we deserialize. We write these files ourselves
# (tens of KB for a year), but the parser must not trust that: anything larger
# is treated as a corrupt cache rather than read into memory.
MAX_CACHE_BYTES = 1024 * 1024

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


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Refuse HTTP redirects on credentialed requests so Bearer tokens never leave the configured origin."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise urllib.error.HTTPError(
            req.full_url, code, "refusing redirect on credentialed request", headers, fp
        )


def _credentialed_opener(request, timeout=REQUEST_TIMEOUT_SECONDS):
    return urllib.request.build_opener(_NoRedirectHandler()).open(request, timeout=timeout)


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
    return parse_graphql(json.loads(_read(request, username, opener or _credentialed_opener)))


def _quote(value: str) -> str:
    from urllib.parse import quote

    return quote(value, safe="")


def read_capped(response, limit: int = MAX_RESPONSE_BYTES,
                deadline: float | None = None) -> bytes:
    """Read a response body, refusing to exceed `limit` bytes or `deadline`.

    Pulls the body a chunk at a time rather than in one read(), so the size
    ceiling is enforced against the socket as the bytes arrive instead of after
    an arbitrarily large body is already in memory. `deadline` is a
    time.monotonic() value; it is what stops a peer that trickles bytes
    forever, since each small chunk keeps resetting the socket timeout.
    """
    chunks: list[bytes] = []
    total = 0
    while True:
        if deadline is not None and time.monotonic() >= deadline:
            raise GitHubError("GitHub did not answer in time")
        # One byte past the limit, so an oversized body is detected rather
        # than silently truncated into a half-parsed calendar.
        chunk = response.read(min(READ_CHUNK_BYTES, limit - total + 1))
        if not chunk:
            return b"".join(chunks)
        total += len(chunk)
        if total > limit:
            raise GitHubError(
                f"GitHub's answer exceeded {limit} bytes, which a contribution "
                "calendar never does -- refusing to read further"
            )
        chunks.append(chunk)


def _read(request, username: str, opener=None) -> str:
    """Perform the request, translating failures into readable messages."""
    open_url = opener or urllib.request.urlopen
    deadline = time.monotonic() + TOTAL_DEADLINE_SECONDS
    try:
        with open_url(request, timeout=REQUEST_TIMEOUT_SECONDS) as response:
            return read_capped(response, MAX_RESPONSE_BYTES, deadline).decode(
                "utf-8", errors="replace")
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


def read_cache(path: str, limit: int = MAX_CACHE_BYTES) -> dict | None:
    """The cached calendar, or None if it is missing, corrupt, or oversized.

    Reads at most `limit` bytes and only then parses, so a cache file that has
    been replaced with something enormous costs one bounded read instead of
    deserializing whatever is on disk.
    """
    try:
        with open(path, "rb") as handle:
            raw = handle.read(limit + 1)
    except OSError:
        return None
    if len(raw) > limit:
        return None  # too big to be one of ours; treat it as corrupt
    try:
        document = json.loads(raw.decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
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
