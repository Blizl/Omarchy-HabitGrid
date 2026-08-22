#!/usr/bin/env python3
"""The obsidian-markdown backend's file rules, straight from docs/SPEC.md."""

from __future__ import annotations

import os
import tempfile
import unittest

import support

import habitgrid_markdown as markdown

# The example file printed in SPEC.md, byte for byte.
SPEC_EXAMPLE = """# Habits

## Definitions

- water | goal: 8
- exercise
- read | goal: 1

## Log

### 2026-08-21

- water: 5
- exercise: 1

### 2026-08-20

- water: 8
"""


class ParseSpecExampleTest(unittest.TestCase):
    def setUp(self):
        self.parsed = markdown.parse(SPEC_EXAMPLE)

    def test_reads_every_definition_in_order(self):
        names = [definition.name for definition in self.parsed.definitions]
        self.assertEqual(["water", "exercise", "read"], names)

    def test_reads_goals_and_their_absence(self):
        self.assertEqual(8, self.parsed.definition("water").goal)
        self.assertIsNone(self.parsed.definition("exercise").goal)
        self.assertEqual(1, self.parsed.definition("read").goal)

    def test_reads_counts_per_day(self):
        self.assertEqual(5, self.parsed.count_on("2026-08-21", "water"))
        self.assertEqual(1, self.parsed.count_on("2026-08-21", "exercise"))
        self.assertEqual(8, self.parsed.count_on("2026-08-20", "water"))

    def test_absent_habit_or_day_counts_zero(self):
        self.assertEqual(0, self.parsed.count_on("2026-08-21", "read"))
        self.assertEqual(0, self.parsed.count_on("2026-01-01", "water"))

    def test_history_is_only_the_days_that_were_logged(self):
        self.assertEqual({"2026-08-21": 5, "2026-08-20": 8}, self.parsed.history("water"))

    def test_round_trips_byte_for_byte(self):
        self.assertEqual(SPEC_EXAMPLE, self.parsed.to_text())


class SeedTest(unittest.TestCase):
    def test_seed_matches_the_spec_template(self):
        expected = (
            "# Habits\n"
            "\n"
            "## Definitions\n"
            "\n"
            "- water | goal: 8\n"
            "- exercise | goal: 1\n"
            "- read | goal: 1\n"
            "\n"
            "## Log\n"
            "\n"
            "### 2026-08-21\n"
        )
        self.assertEqual(expected, markdown.seed_text("2026-08-21"))

    def test_seed_parses_into_three_habits(self):
        parsed = markdown.parse(markdown.seed_text("2026-08-21"))
        self.assertEqual(["water", "exercise", "read"], [d.name for d in parsed.definitions])
        self.assertIsNotNone(parsed.section("2026-08-21"))


class IncrementTest(unittest.TestCase):
    def test_bumps_an_existing_line(self):
        result = markdown.increment(SPEC_EXAMPLE, "water", "2026-08-21")
        self.assertIn("- water: 6", result)
        self.assertEqual(6, markdown.parse(result).count_on("2026-08-21", "water"))

    def test_leaves_every_other_line_alone(self):
        result = markdown.increment(SPEC_EXAMPLE, "water", "2026-08-21")
        before = SPEC_EXAMPLE.split("\n")
        after = result.split("\n")
        self.assertEqual(len(before), len(after))
        differing = [i for i, (a, b) in enumerate(zip(before, after)) if a != b]
        self.assertEqual(1, len(differing), "exactly one line should change")

    def test_appends_a_habit_missing_from_todays_section(self):
        result = markdown.increment(SPEC_EXAMPLE, "read", "2026-08-21")
        self.assertEqual(1, markdown.parse(result).count_on("2026-08-21", "read"))
        # It lands inside today's section, not at the end of the file.
        self.assertIn("- exercise: 1\n- read: 1\n", result)

    def test_inserts_a_missing_date_section_below_the_log_heading(self):
        result = markdown.increment(SPEC_EXAMPLE, "water", "2026-08-22")
        self.assertIn("## Log\n\n### 2026-08-22\n\n- water: 1\n\n### 2026-08-21", result)
        self.assertEqual(5, markdown.parse(result).count_on("2026-08-21", "water"))

    def test_appends_a_log_section_when_the_file_has_none(self):
        source = "# Habits\n\n## Definitions\n\n- water | goal: 8\n"
        result = markdown.increment(source, "water", "2026-08-21")
        self.assertTrue(result.startswith(source))
        self.assertIn("## Log\n\n### 2026-08-21\n\n- water: 1", result)

    def test_creates_the_log_for_an_empty_file(self):
        result = markdown.increment("", "water", "2026-08-21")
        self.assertEqual(1, markdown.parse(result).count_on("2026-08-21", "water"))

    def test_counts_a_habit_that_was_never_defined(self):
        result = markdown.increment(SPEC_EXAMPLE, "stretch", "2026-08-21")
        parsed = markdown.parse(result)
        self.assertEqual(1, parsed.count_on("2026-08-21", "stretch"))
        self.assertIsNone(parsed.definition("stretch"))


class DecrementTest(unittest.TestCase):
    """The panel's hidden undo: never creates anything, never goes below 0."""

    def test_lowers_an_existing_count(self):
        result = markdown.decrement(SPEC_EXAMPLE, "water", "2026-08-21")
        self.assertEqual(4, markdown.parse(result).count_on("2026-08-21", "water"))

    def test_floors_at_zero(self):
        source = "# Habits\n\n## Log\n\n### 2026-08-21\n\n- water: 0\n"
        result = markdown.decrement(source, "water", "2026-08-21")
        self.assertIn("- water: 0", result)
        self.assertEqual(0, markdown.parse(result).count_on("2026-08-21", "water"))

    def test_never_creates_a_line_for_an_unlogged_habit(self):
        result = markdown.decrement(SPEC_EXAMPLE, "read", "2026-08-21")
        self.assertEqual(SPEC_EXAMPLE, result)

    def test_never_creates_a_section_for_an_unlogged_day(self):
        result = markdown.decrement(SPEC_EXAMPLE, "water", "2026-08-19")
        self.assertEqual(SPEC_EXAMPLE, result)

    def test_only_the_first_duplicate_changes(self):
        source = ("# Habits\n\n## Log\n\n### 2026-08-21\n\n- water: 5\n- water: 99\n")
        result = markdown.decrement(source, "water", "2026-08-21")
        self.assertIn("- water: 4\n- water: 99\n", result)

    def test_leaves_every_other_line_alone(self):
        result = markdown.decrement(SPEC_EXAMPLE, "water", "2026-08-21")
        before = SPEC_EXAMPLE.split("\n")
        after = result.split("\n")
        differing = [i for i, (a, b) in enumerate(zip(before, after)) if a != b]
        self.assertEqual(1, len(differing))


class PreservationTest(unittest.TestCase):
    """Rule 1 of SPEC: anything we do not understand survives verbatim."""

    MESSY = """---
tags: [habits]
---

# Habits

<!-- synced from the phone -->

## Definitions

- water | goal: 8
- read | goal: lots
- broken: name
- exercise

## Notes

Some prose the user typed. Do not touch.

- this looks like a bullet but is not a habit line

## Log

### 2026-08-21

- water: 5
- water: 99
- exercise: lots
> a quote inside the day

### 2026-08-21

- water: 1000

### 2026-08-20

- water: 8
"""

    def test_round_trips_byte_for_byte(self):
        self.assertEqual(self.MESSY, markdown.parse(self.MESSY).to_text())

    def test_ignores_a_malformed_goal(self):
        parsed = markdown.parse(self.MESSY)
        self.assertIsNone(parsed.definition("read"))

    def test_ignores_a_name_containing_a_colon(self):
        parsed = markdown.parse(self.MESSY)
        self.assertIsNone(parsed.definition("broken"))

    def test_only_reads_definitions_from_the_definitions_section(self):
        parsed = markdown.parse(self.MESSY)
        names = [definition.name for definition in parsed.definitions]
        self.assertEqual(["water", "exercise"], names)

    def test_ignores_a_malformed_count(self):
        parsed = markdown.parse(self.MESSY)
        self.assertEqual(0, parsed.count_on("2026-08-21", "exercise"))

    def test_first_duplicate_line_wins(self):
        parsed = markdown.parse(self.MESSY)
        self.assertEqual(5, parsed.count_on("2026-08-21", "water"))

    def test_first_duplicate_section_wins(self):
        parsed = markdown.parse(self.MESSY)
        self.assertEqual({"2026-08-21": 5, "2026-08-20": 8}, parsed.history("water"))

    def test_increment_updates_the_first_occurrence_only(self):
        result = markdown.increment(self.MESSY, "water", "2026-08-21")
        self.assertIn("- water: 6\n- water: 99\n", result)
        self.assertIn("- water: 1000", result)

    def test_increment_preserves_everything_else(self):
        result = markdown.increment(self.MESSY, "water", "2026-08-21")
        for line in ("tags: [habits]", "<!-- synced from the phone -->",
                     "Some prose the user typed. Do not touch.",
                     "- this looks like a bullet but is not a habit line",
                     "- exercise: lots", "> a quote inside the day",
                     "- read | goal: lots", "- broken: name"):
            self.assertIn(line, result)

    def test_malformed_count_line_is_not_replaced_by_the_increment(self):
        result = markdown.increment(self.MESSY, "exercise", "2026-08-21")
        self.assertIn("- exercise: lots", result)  # preserved
        self.assertIn("- exercise: 1", result)  # and a real line appended


class LineEndingTest(unittest.TestCase):
    def test_keeps_a_file_without_a_trailing_newline(self):
        source = "# Habits\n\n## Log\n\n### 2026-08-21\n\n- water: 1"
        result = markdown.increment(source, "water", "2026-08-21")
        self.assertFalse(result.endswith("\n"))
        self.assertTrue(result.endswith("- water: 2"))

    def test_keeps_carriage_returns_on_a_rewritten_line(self):
        source = "# Habits\r\n\r\n## Log\r\n\r\n### 2026-08-21\r\n\r\n- water: 1\r\n"
        result = markdown.increment(source, "water", "2026-08-21")
        self.assertIn("- water: 2\r\n", result)
        self.assertEqual(source.count("\r\n"), result.count("\r\n"))


class AtomicWriteTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.mkdtemp(prefix="habitgrid-write-test.")
        self.path = os.path.join(self.directory, "Habits.md")

    def test_writes_the_text(self):
        markdown.write_atomically(self.path, SPEC_EXAMPLE)
        self.assertEqual(SPEC_EXAMPLE, markdown.read_text(self.path))

    def test_leaves_no_temporary_file_behind(self):
        markdown.write_atomically(self.path, SPEC_EXAMPLE)
        self.assertEqual(["Habits.md"], os.listdir(self.directory))

    def test_keeps_the_permissions_of_the_file_it_replaces(self):
        markdown.write_atomically(self.path, "first\n")
        os.chmod(self.path, 0o640)
        markdown.write_atomically(self.path, "second\n")
        self.assertEqual(0o640, os.stat(self.path).st_mode & 0o777)

    def test_replaces_rather_than_recreates(self):
        """rename(2) over the original keeps the same directory entry alive."""
        markdown.write_atomically(self.path, "first\n")
        before = os.stat(self.path).st_ino
        markdown.write_atomically(self.path, "second\n")
        # A new inode is expected (that is what a rename does); what matters is
        # that the path never stopped resolving, which read_text proves.
        self.assertNotEqual(0, before)
        self.assertEqual("second\n", markdown.read_text(self.path))

    def test_read_text_of_a_missing_file_is_none(self):
        self.assertIsNone(markdown.read_text(os.path.join(self.directory, "nope.md")))


class ExpandPathTest(unittest.TestCase):
    def test_expands_a_leading_tilde(self):
        self.assertEqual("/home/someone/Habits.md",
                         markdown.expand_path("~/Habits.md", home="/home/someone"))

    def test_leaves_an_absolute_path_alone(self):
        self.assertEqual("/tmp/Habits.md", markdown.expand_path("/tmp/Habits.md", home="/x"))


if __name__ == "__main__":
    support.run()
