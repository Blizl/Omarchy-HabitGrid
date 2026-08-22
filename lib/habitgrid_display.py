"""Turning a backend's raw habit JSON into the model the panel draws.

This is SPEC's "Display contract" -- intensity levels, streaks, and the
GitHub-style contribution grid -- and it lives on the plugin side of the
backend boundary on purpose: a backend author should only have to report
counts, never re-implement heatmap maths.

The QML never computes any of this. It receives finished cells (date, count,
level) laid out in columns of weeks, so the graph component stays a dumb,
self-contained renderer.

Everything here is deliberately forgiving about its input. A backend is someone
else's program; one habit with a broken shape must not blank the whole panel.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from datetime import date, timedelta

# GitHub's layout: columns are weeks running Sunday->Saturday, 53 of them.
GRID_WEEKS = 53
DAYS_PER_WEEK = 7
MAX_LEVEL = 4

MONTH_LABELS = (
    "Jan", "Feb", "Mar", "Apr", "May", "Jun",
    "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
)


@dataclass
class Habit:
    """One habit, normalised out of whatever the backend reported."""

    name: str
    goal: int | None
    count: int  # today's count
    history: dict[str, int] = field(default_factory=dict)
    # What the chip shows, when that differs from the name a tooltip reads out
    # ("@blizl" on the chip, "133 × contributions" in the tooltip).
    label: str = ""


# --------------------------------------------------------------------------
# Normalising backend output
# --------------------------------------------------------------------------


def normalize(payload, today: date) -> list[Habit]:
    """Read `<backend> list` output into Habit objects, skipping broken ones."""
    habits = payload.get("habits") if isinstance(payload, dict) else None
    if not isinstance(habits, list):
        return []

    normalized = []
    for raw in habits:
        habit = _normalize_one(raw, today)
        if habit is not None:
            normalized.append(habit)
    return normalized


def _normalize_one(raw, today: date) -> Habit | None:
    if not isinstance(raw, dict):
        return None
    name = raw.get("name")
    if not isinstance(name, str) or name.strip() == "":
        return None

    history = _clean_history(raw.get("history"))
    count = _non_negative_int(raw.get("today"))
    if count is None:
        count = history.get(today.isoformat(), 0)
    history[today.isoformat()] = count  # the explicit `today` always wins

    label = raw.get("label")
    return Habit(
        name=name.strip(),
        goal=_positive_int(raw.get("goal")),
        count=count,
        history=history,
        label=label.strip() if isinstance(label, str) and label.strip() else name.strip(),
    )


def _clean_history(raw) -> dict[str, int]:
    """Keep the {"YYYY-MM-DD": count} pairs that make sense, drop the rest."""
    if not isinstance(raw, dict):
        return {}

    history: dict[str, int] = {}
    for key, value in raw.items():
        if not isinstance(key, str):
            continue
        try:
            date.fromisoformat(key)
        except ValueError:
            continue
        count = _non_negative_int(value)
        if count is not None:
            history[key] = count
    return history


def _non_negative_int(value) -> int | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    if value < 0:
        return None
    return int(value)


def _positive_int(value) -> int | None:
    count = _non_negative_int(value)
    if count is None or count <= 0:
        return None
    return count


# --------------------------------------------------------------------------
# SPEC display contract
# --------------------------------------------------------------------------


def intensity_level(count: int, goal: int | None, reference: int) -> int:
    """GitHub-style 0-4 intensity for one day of one habit.

    The ramp is SPEC's: level = clamp(ceil(4 * count / reference), 1, 4), so a
    day that meets the reference is full brightness. `reference` is the goal
    when there is one, and `window_reference()` otherwise.
    """
    if count <= 0:
        return 0
    effective = goal if goal else max(reference, 1)
    return min(MAX_LEVEL, max(1, math.ceil(MAX_LEVEL * count / effective)))


def window_reference(counts: list[int]) -> int:
    """The "a good day" mark for a habit with no goal: p75 of its active days.

    SPEC's display contract says to use the window's maximum here. In practice
    that flattens any habit with an occasional huge day -- a GitHub calendar
    with one 133-commit afternoon renders as a year of palest green, because
    every ordinary day is under a quarter of the maximum. The 75th percentile
    of the days that happened puts a typical day at full brightness and still
    leaves headroom, which is what design/DESIGN.md §5 asks for.

    This is the one place the plugin departs from SPEC.md's display contract;
    goal-based levels, which every client shares, follow SPEC exactly.
    """
    active = sorted(count for count in counts if count > 0)
    if not active:
        return 1
    rank = math.ceil(0.75 * len(active)) - 1
    return max(1, active[max(0, rank)])


def current_streak(history: dict[str, int], today: date) -> int:
    """Consecutive active days (count >= 1) ending today.

    A day the user has not got to yet must not read as a broken streak, so an
    inactive today falls back to counting a streak that ended yesterday.
    """
    cursor = today
    if not _is_active(history, cursor):
        cursor = today - timedelta(days=1)
        if not _is_active(history, cursor):
            return 0

    streak = 0
    while _is_active(history, cursor):
        streak += 1
        cursor -= timedelta(days=1)
    return streak


def _is_active(history: dict[str, int], day: date) -> bool:
    return history.get(day.isoformat(), 0) >= 1


# --------------------------------------------------------------------------
# The contribution grid
# --------------------------------------------------------------------------


def window_start(today: date, weeks: int = GRID_WEEKS) -> date:
    """The Sunday that opens the rolling window."""
    return _sunday_of(today) - timedelta(weeks=weeks - 1)


def _sunday_of(day: date) -> date:
    # date.weekday() is Monday=0 .. Sunday=6; GitHub's weeks start on Sunday.
    return day - timedelta(days=(day.weekday() + 1) % DAYS_PER_WEEK)


def anchor_date(today: date, year: int | None) -> date:
    """The day the window ends on: today, or Dec 31 of the chosen year."""
    return today if year is None else date(year, 12, 31)


def window_bounds(today: date, year: int | None = None,
                  weeks: int = GRID_WEEKS) -> tuple[date, date]:
    """The 53 full Sun-Sat weeks ending with the week containing the anchor.

    One geometry for every view (DESIGN §15.1): a real calendar year would
    need a 54th column in a leap year that starts on a Saturday, and a second
    layout is a worse price than the one day that costs us.
    """
    anchor = anchor_date(today, year)
    first = _sunday_of(anchor) - timedelta(weeks=weeks - 1)
    last = first + timedelta(days=weeks * DAYS_PER_WEEK - 1)
    return first, last


def window_days(today: date, year: int | None = None,
                weeks: int = GRID_WEEKS) -> list[date]:
    """Every day the graph actually draws: in the window, and not in the future."""
    first, last = window_bounds(today, year, weeks)
    last = min(last, today)
    if last < first:
        return []
    return [first + timedelta(days=offset) for offset in range((last - first).days + 1)]


def summarize(habit: Habit, today: date, year: int | None = None,
              weeks: int = GRID_WEEKS) -> dict:
    """The numbers on a habit's chip and stats line."""
    counts = [habit.history.get(day.isoformat(), 0) for day in window_days(today, year, weeks)]
    reference = window_reference(counts)
    return {
        "name": habit.name,
        "label": habit.label or habit.name,
        "goal": habit.goal or 0,
        "count": habit.count,
        # The chip's status dot is painted with today's own level.
        "level": intensity_level(habit.count, habit.goal, reference),
        "streak": current_streak(habit.history, today),
        "best": best_streak(counts),
        "total": sum(counts),
        "activeDays": sum(1 for count in counts if count >= 1),
    }


def best_streak(counts: list[int]) -> int:
    """The longest run of consecutive active days in the window."""
    best = 0
    run = 0
    for count in counts:
        run = run + 1 if count >= 1 else 0
        best = max(best, run)
    return best


def build_grid(habit: Habit, today: date, year: int | None = None,
               weeks: int = GRID_WEEKS) -> dict:
    """The finished cell model: columns of weeks, Sunday at the top.

    Days outside the window -- before it starts, or still to come -- are `null`
    cells rather than level 0, so the graph stops where the data does, exactly
    like GitHub's.
    """
    first, last = window_bounds(today, year, weeks)
    days = window_days(today, year, weeks)
    counts = {day: habit.history.get(day.isoformat(), 0) for day in days}
    window_max = max(counts.values(), default=0)
    reference = window_reference(list(counts.values()))

    columns = []
    for week_index in range(weeks):
        column_start = first + timedelta(weeks=week_index)
        column = []
        for weekday in range(DAYS_PER_WEEK):
            day = column_start + timedelta(days=weekday)
            if day > today:
                column.append(None)  # a cell is undrawn iff it is in the future
                continue
            count = counts.get(day, 0)
            column.append(
                {
                    "date": day.isoformat(),
                    "count": count,
                    "level": intensity_level(count, habit.goal, reference),
                }
            )
        columns.append(column)

    shows_today = first <= today <= last
    return {
        "habit": habit.name,
        "goal": habit.goal or 0,
        "year": year,
        "weeks": columns,
        "months": _month_labels(first, weeks, year),
        "maxCount": window_max,
        "firstDate": first.isoformat(),
        "lastDate": last.isoformat(),
        "loggedDays": sum(1 for count in counts.values() if count >= 1),
        "windowDays": len(days),
        # Where today sits, so the panel's keyboard cursor needs no date maths.
        # -1 when the window does not include today (a past year).
        "todayColumn": (today - first).days // DAYS_PER_WEEK if shows_today else -1,
        "todayRow": (today.weekday() + 1) % DAYS_PER_WEEK if shows_today else -1,
    }


def _month_labels(first: date, columns: int, year: int | None) -> list[dict]:
    """A `MMM` label above the column whose week contains the 1st.

    Two guards keep the strip readable: labels stay at least three columns
    apart so neighbours cannot collide, and none is placed in the last two
    columns where it would overflow the right edge.
    """
    labels: list[dict] = []
    last_labelled = None
    for week_index in range(columns):
        column_start = first + timedelta(weeks=week_index)
        if column_start.day > DAYS_PER_WEEK:
            continue  # this week does not contain the 1st
        if last_labelled is not None and week_index - last_labelled < 3:
            continue
        if week_index > columns - 3:
            continue
        # In a year view the first column often belongs to the previous
        # December; labelling it makes the strip read as the wrong year.
        if year is not None and week_index == 0 and column_start.year < year:
            continue
        labels.append({
            "label": MONTH_LABELS[column_start.month - 1],
            "column": week_index,
        })
        last_labelled = week_index
    return labels


def years_with_data(habits: list[Habit], today: date,
                    reported: list[int] | None = None) -> list[int]:
    """The years the year stepper offers, newest first (DESIGN §15.2).

    A year is offered when it is over -- its Dec 31 anchor has passed -- and
    something was actually logged in it. The current year is therefore never
    offered: it would be a half-empty duplicate of the default `Past year`.

    Years come from two places: whatever the visible history happens to touch,
    and whatever the backends explicitly reported. A backend only has to send
    371 days of history, so a file with a decade in it would otherwise offer
    only last year.
    """
    years: set[int] = set(reported or [])
    for habit in habits:
        for day, count in habit.history.items():
            if count < 1:
                continue
            try:
                years.add(date.fromisoformat(day).year)
            except ValueError:
                continue
    return sorted((year for year in years if date(year, 12, 31) <= today), reverse=True)
