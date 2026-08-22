#!/usr/bin/env python3
"""SPEC's display contract: intensity levels, streaks, and the grid model."""

from __future__ import annotations

import unittest
from datetime import date, timedelta

import support

import habitgrid_display as display

TODAY = date(2026, 8, 21)  # a Friday


def history_for(*days_and_counts) -> dict[str, int]:
    return {day.isoformat(): count for day, count in days_and_counts}


def days_before(count: int) -> list[date]:
    return [TODAY - timedelta(days=offset) for offset in range(count)]


class IntensityLevelTest(unittest.TestCase):
    def test_zero_is_level_zero(self):
        self.assertEqual(0, display.intensity_level(0, 8, 8))

    def test_a_goal_scales_to_four_levels(self):
        # SPEC: level = clamp(ceil(4 * count / goal), 1, 4)
        self.assertEqual(1, display.intensity_level(1, 8, 8))
        self.assertEqual(1, display.intensity_level(2, 8, 8))
        self.assertEqual(2, display.intensity_level(3, 8, 8))
        self.assertEqual(2, display.intensity_level(4, 8, 8))
        self.assertEqual(3, display.intensity_level(5, 8, 8))
        self.assertEqual(4, display.intensity_level(7, 8, 8))
        self.assertEqual(4, display.intensity_level(8, 8, 8))

    def test_beating_the_goal_stays_at_four(self):
        self.assertEqual(4, display.intensity_level(80, 8, 80))

    def test_a_goal_of_one_makes_any_count_full(self):
        self.assertEqual(4, display.intensity_level(1, 1, 1))

    def test_without_a_goal_the_window_reference_sets_the_scale(self):
        self.assertEqual(1, display.intensity_level(1, None, 4))
        self.assertEqual(2, display.intensity_level(2, None, 4))
        self.assertEqual(3, display.intensity_level(3, None, 4))
        self.assertEqual(4, display.intensity_level(4, None, 4))

    def test_without_a_goal_or_any_history_the_scale_is_one(self):
        self.assertEqual(4, display.intensity_level(1, None, 0))


class WindowReferenceTest(unittest.TestCase):
    """p75 of the active days, so a typical day reads as a good day."""

    def test_uses_the_seventy_fifth_percentile_of_active_days(self):
        # Nearest rank: ceil(0.75 * n) counting from 1.
        self.assertEqual(3, display.window_reference([1, 2, 3, 4]))
        self.assertEqual(12, display.window_reference([2, 4, 6, 8, 10, 12, 14, 16]))

    def test_ignores_days_with_no_activity(self):
        self.assertEqual(3, display.window_reference([0, 0, 1, 2, 0, 3, 4, 0]))

    def test_one_huge_day_does_not_flatten_the_rest(self):
        # The failure this rule exists to prevent: with max as the reference,
        # every ordinary day here would sit at level 1.
        counts = [5] * 20 + [200]
        self.assertEqual(5, display.window_reference(counts))
        self.assertEqual(4, display.intensity_level(5, None, display.window_reference(counts)))

    def test_an_empty_window_still_has_a_scale(self):
        self.assertEqual(1, display.window_reference([]))
        self.assertEqual(1, display.window_reference([0, 0, 0]))


class StreakTest(unittest.TestCase):
    def test_counts_consecutive_days_ending_today(self):
        history = history_for(*[(day, 1) for day in days_before(3)])
        self.assertEqual(3, display.current_streak(history, TODAY))

    def test_an_unstarted_today_does_not_break_yesterdays_streak(self):
        history = history_for(*[(day, 1) for day in days_before(4)[1:]])
        self.assertEqual(3, display.current_streak(history, TODAY))

    def test_two_idle_days_end_the_streak(self):
        history = history_for(*[(day, 1) for day in days_before(5)[2:]])
        self.assertEqual(0, display.current_streak(history, TODAY))

    def test_a_gap_stops_the_count(self):
        history = history_for(
            (TODAY, 1), (TODAY - timedelta(days=1), 1), (TODAY - timedelta(days=3), 1)
        )
        self.assertEqual(2, display.current_streak(history, TODAY))

    def test_zero_counts_are_not_active_days(self):
        history = history_for((TODAY, 0), (TODAY - timedelta(days=1), 0))
        self.assertEqual(0, display.current_streak(history, TODAY))

    def test_meeting_the_goal_is_not_required(self):
        history = history_for((TODAY, 1))  # goal might be 8; one still counts
        self.assertEqual(1, display.current_streak(history, TODAY))

    def test_no_history_is_no_streak(self):
        self.assertEqual(0, display.current_streak({}, TODAY))


class NormalizeTest(unittest.TestCase):
    def test_reads_the_contract_shape(self):
        habits = display.normalize(
            {"habits": [{"name": "water", "goal": 8, "today": 5,
                         "history": {"2026-08-20": 8}}]}, TODAY)
        self.assertEqual(1, len(habits))
        self.assertEqual("water", habits[0].name)
        self.assertEqual(8, habits[0].goal)
        self.assertEqual(5, habits[0].count)
        self.assertEqual(8, habits[0].history["2026-08-20"])

    def test_today_wins_over_the_history_entry(self):
        habits = display.normalize(
            {"habits": [{"name": "water", "today": 5,
                         "history": {"2026-08-21": 99}}]}, TODAY)
        self.assertEqual(5, habits[0].count)
        self.assertEqual(5, habits[0].history["2026-08-21"])

    def test_today_falls_back_to_the_history_entry(self):
        habits = display.normalize(
            {"habits": [{"name": "water", "history": {"2026-08-21": 4}}]}, TODAY)
        self.assertEqual(4, habits[0].count)

    def test_a_missing_or_zero_goal_means_no_goal(self):
        habits = display.normalize(
            {"habits": [{"name": "a"}, {"name": "b", "goal": 0}, {"name": "c", "goal": None}]},
            TODAY)
        self.assertEqual([None, None, None], [habit.goal for habit in habits])

    def test_broken_habits_are_skipped_not_fatal(self):
        habits = display.normalize(
            {"habits": ["nope", 7, None, {}, {"name": ""}, {"name": "good"}]}, TODAY)
        self.assertEqual(["good"], [habit.name for habit in habits])

    def test_nonsense_history_entries_are_dropped(self):
        habits = display.normalize(
            {"habits": [{"name": "a", "history": {
                "2026-08-20": 3, "not-a-date": 9, "2026-08-19": "lots", "2026-08-18": -2,
            }}]}, TODAY)
        self.assertEqual({"2026-08-20": 3, "2026-08-21": 0}, habits[0].history)

    def test_a_payload_without_habits_is_empty(self):
        self.assertEqual([], display.normalize({}, TODAY))
        self.assertEqual([], display.normalize({"habits": "no"}, TODAY))
        self.assertEqual([], display.normalize(None, TODAY))


class BestStreakTest(unittest.TestCase):
    def test_finds_the_longest_run(self):
        self.assertEqual(3, display.best_streak([1, 0, 1, 1, 1, 0, 1]))

    def test_a_run_at_the_end_counts(self):
        self.assertEqual(2, display.best_streak([1, 0, 1, 1]))

    def test_no_active_days_is_zero(self):
        self.assertEqual(0, display.best_streak([0, 0, 0]))
        self.assertEqual(0, display.best_streak([]))


class SummarizeTest(unittest.TestCase):
    def test_totals_the_displayed_window(self):
        habit = display.Habit(name="water", goal=8, count=5,
                              history=history_for((TODAY, 5), (TODAY - timedelta(days=1), 3)))
        summary = display.summarize(habit, TODAY)
        self.assertEqual({"name": "water", "label": "water", "goal": 8, "count": 5,
                          "level": 3, "streak": 2, "best": 2, "total": 8,
                          "activeDays": 2}, summary)

    def test_reports_todays_level_for_the_chip_dot(self):
        habit = display.Habit(name="water", goal=8, count=0, history={})
        self.assertEqual(0, display.summarize(habit, TODAY)["level"])

    def test_days_outside_the_window_are_not_counted(self):
        old = TODAY - timedelta(days=400)
        habit = display.Habit(name="water", goal=None, count=0, history=history_for((old, 9)))
        summary = display.summarize(habit, TODAY)
        self.assertEqual(0, summary["total"])
        self.assertEqual(0, summary["activeDays"])
        self.assertEqual(0, summary["goal"], "no goal is reported as 0")


class WindowModelTest(unittest.TestCase):
    """DESIGN §15.1: one geometry -- 53 weeks ending with the anchor's week."""

    def test_the_rolling_window_ends_with_todays_week(self):
        first, last = display.window_bounds(TODAY)
        self.assertEqual(6, first.weekday(), "windows open on a Sunday")
        self.assertEqual(371, (last - first).days + 1)
        self.assertLessEqual(TODAY, last)

    def test_a_year_view_ends_with_the_week_of_december_31(self):
        first, last = display.window_bounds(TODAY, 2025)
        self.assertLessEqual(first, date(2025, 1, 1))
        self.assertGreaterEqual(last, date(2025, 12, 31))
        self.assertEqual(371, (last - first).days + 1)

    def test_every_year_is_covered_except_the_documented_two(self):
        """The known gap: a leap year starting on a Saturday spans 372 days,
        so its Dec-31-anchored window cannot include January 1st."""
        missing = []
        for year in range(2015, 2081):
            first, _ = display.window_bounds(date(year + 1, 6, 1), year)
            if first > date(year, 1, 1):
                missing.append(year)
        self.assertEqual([2028, 2056], missing)

        for year in missing:
            january_first = date(year, 1, 1)
            self.assertEqual(5, january_first.weekday(), "a Saturday")
            self.assertTrue(year % 4 == 0 and (year % 100 != 0 or year % 400 == 0))


class YearsOfferedTest(unittest.TestCase):
    """DESIGN §15.2: finished years that actually have entries, newest first."""

    def habit_with(self, *days) -> display.Habit:
        return display.Habit(name="x", goal=None, count=0,
                             history={day: count for day, count in days})

    def test_offers_finished_years_that_have_data(self):
        habit = self.habit_with(("2024-03-01", 1), ("2025-07-04", 2))
        self.assertEqual([2025, 2024], display.years_with_data([habit], TODAY))

    def test_never_offers_the_current_year(self):
        habit = self.habit_with(("2026-08-01", 3))
        self.assertEqual([], display.years_with_data([habit], TODAY))

    def test_skips_years_with_nothing_logged(self):
        habit = self.habit_with(("2024-03-01", 1), ("2025-07-04", 0))
        self.assertEqual([2024], display.years_with_data([habit], TODAY))

    def test_unions_every_habit(self):
        first = self.habit_with(("2024-03-01", 1))
        second = self.habit_with(("2025-07-04", 1))
        self.assertEqual([2025, 2024], display.years_with_data([first, second], TODAY))

    def test_no_data_offers_nothing(self):
        self.assertEqual([], display.years_with_data([], TODAY))


class YearGridTest(unittest.TestCase):
    def setUp(self):
        self.habit = display.Habit(
            name="water", goal=8, count=0,
            history={"2025-03-04": 8, "2025-12-31": 4, "2026-01-02": 2},
        )
        self.grid = display.build_grid(self.habit, TODAY, 2025)

    def test_keeps_the_same_geometry_as_the_rolling_view(self):
        self.assertEqual(53, len(self.grid["weeks"]))
        for column in self.grid["weeks"]:
            self.assertEqual(7, len(column))

    def test_nothing_is_in_the_future_so_every_cell_is_drawn(self):
        drawn = [cell for column in self.grid["weeks"] for cell in column if cell]
        self.assertEqual(371, len(drawn))

    def test_covers_the_whole_year(self):
        self.assertLessEqual(self.grid["firstDate"], "2025-01-01")
        self.assertGreaterEqual(self.grid["lastDate"], "2025-12-31")

    def test_shows_spillover_days_from_the_neighbouring_years(self):
        dates = {cell["date"]: cell["count"]
                 for column in self.grid["weeks"] for cell in column if cell}
        self.assertEqual(2, dates.get("2026-01-02"), "real data, so it is shown")

    def test_today_is_not_in_a_past_year(self):
        self.assertEqual(-1, self.grid["todayColumn"])
        self.assertEqual(-1, self.grid["todayRow"])

    def test_reports_the_days_it_covers(self):
        self.assertEqual(371, self.grid["windowDays"])
        self.assertEqual(3, self.grid["loggedDays"])

    def test_does_not_label_column_zero_with_the_previous_december(self):
        first_label = self.grid["months"][0]
        if first_label["column"] == 0:
            self.assertNotEqual("Dec", first_label["label"])


class GridTest(unittest.TestCase):
    def setUp(self):
        self.habit = display.Habit(
            name="water", goal=8, count=5,
            history=history_for((TODAY, 5), (TODAY - timedelta(days=1), 8)),
        )
        self.grid = display.build_grid(self.habit, TODAY)

    def test_has_fifty_three_columns_of_seven(self):
        self.assertEqual(53, len(self.grid["weeks"]))
        for column in self.grid["weeks"]:
            self.assertEqual(7, len(column))

    def test_columns_start_on_sunday(self):
        first = date.fromisoformat(self.grid["weeks"][0][0]["date"])
        self.assertEqual(6, first.weekday(), "weekday() 6 is Sunday")

    def test_the_window_ends_with_todays_week(self):
        # 53 *full* weeks, so the window runs to the Saturday of this week;
        # the days after today are simply not drawn.
        self.assertEqual("2026-08-22", self.grid["lastDate"])
        self.assertGreaterEqual(self.grid["lastDate"], TODAY.isoformat())

    def test_the_future_has_no_squares(self):
        last_column = self.grid["weeks"][-1]
        # 2026-08-21 is a Friday, so only Saturday is still to come.
        self.assertIsNone(last_column[6])
        self.assertEqual(TODAY.isoformat(), last_column[5]["date"])

    def test_every_square_carries_date_count_and_level(self):
        cell = self.grid["weeks"][-1][5]
        self.assertEqual({"date": "2026-08-21", "count": 5, "level": 3}, cell)

    def test_dates_run_in_order_with_no_gaps(self):
        seen = [cell["date"] for column in self.grid["weeks"] for cell in column if cell]
        self.assertEqual(sorted(seen), seen)
        self.assertEqual(len(set(seen)), len(seen))
        span = date.fromisoformat(seen[-1]) - date.fromisoformat(seen[0])
        self.assertEqual(span.days + 1, len(seen))

    def test_reports_the_busiest_day(self):
        self.assertEqual(8, self.grid["maxCount"])

    def test_month_labels_sit_on_the_week_containing_the_first(self):
        for month in self.grid["months"]:
            start = date.fromisoformat(
                self.grid["weeks"][month["column"]][0]["date"]
                if self.grid["weeks"][month["column"]][0]
                else self.grid["firstDate"])
            self.assertLessEqual(start.day, 7)
            self.assertEqual(display.MONTH_LABELS[start.month - 1], month["label"])

    def test_month_labels_never_collide_or_overflow(self):
        columns = [month["column"] for month in self.grid["months"]]
        self.assertEqual(sorted(columns), columns)
        for earlier, later in zip(columns, columns[1:]):
            self.assertGreaterEqual(later - earlier, 3, "labels must stay 3 columns apart")
        for column in columns:
            self.assertLessEqual(column, 50, "no label may overflow the right edge")

    def test_says_where_today_is(self):
        self.assertEqual(52, self.grid["todayColumn"])
        self.assertEqual(5, self.grid["todayRow"], "2026-08-21 is a Friday")
        cell = self.grid["weeks"][self.grid["todayColumn"]][self.grid["todayRow"]]
        self.assertEqual(TODAY.isoformat(), cell["date"])

    def test_names_the_habit_and_its_goal(self):
        self.assertEqual("water", self.grid["habit"])
        self.assertEqual(8, self.grid["goal"])


if __name__ == "__main__":
    support.run()
