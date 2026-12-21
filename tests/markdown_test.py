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


class ValidateNameTest(unittest.TestCase):
    """SPEC's one rule about names, and nothing more."""

    def test_trims_what_the_user_typed(self):
        self.assertEqual("water", markdown.validate_name("  water  "))

    def test_keeps_inner_spaces_and_non_ascii(self):
        self.assertEqual("morning café", markdown.validate_name("morning café"))

    def test_refuses_an_empty_name(self):
        for name in ("", "   ", "\t"):
            with self.assertRaises(ValueError):
                markdown.validate_name(name)

    def test_refuses_the_two_characters_spec_forbids(self):
        for name in ("a:b", "a|b", "goal: 8"):
            with self.assertRaises(ValueError) as raised:
                markdown.validate_name(name)
            self.assertIn("must not contain", str(raised.exception))

    def test_refuses_a_name_that_would_span_two_lines(self):
        with self.assertRaises(ValueError):
            markdown.validate_name("water\n- exercise")


class AddDefinitionTest(unittest.TestCase):
    """Adding a habit: one bullet appended, every other byte untouched."""

    def test_appends_after_the_last_definition(self):
        result = markdown.add_definition(SPEC_EXAMPLE, "stretch")
        self.assertIn("- read | goal: 1\n- stretch\n", result)
        self.assertEqual(["water", "exercise", "read", "stretch"],
                         [d.name for d in markdown.parse(result).definitions])

    def test_changes_nothing_but_the_line_it_adds(self):
        result = markdown.add_definition(SPEC_EXAMPLE, "stretch")
        before = SPEC_EXAMPLE.split("\n")
        after = result.split("\n")
        self.assertEqual(len(before) + 1, len(after))
        for line in before:
            self.assertIn(line, after)

    def test_the_new_habit_starts_with_no_goal_and_no_history(self):
        parsed = markdown.parse(markdown.add_definition(SPEC_EXAMPLE, "stretch"))
        self.assertIsNone(parsed.definition("stretch").goal)
        self.assertEqual({}, parsed.history("stretch"))

    def test_trims_the_name_before_writing_it(self):
        result = markdown.add_definition(SPEC_EXAMPLE, "  stretch  ")
        self.assertIn("- stretch\n", result)

    def test_refuses_a_habit_that_is_already_defined(self):
        with self.assertRaises(ValueError) as raised:
            markdown.add_definition(SPEC_EXAMPLE, "water")
        self.assertIn("already defined", str(raised.exception))

    def test_refuses_a_habit_that_differs_only_in_case(self):
        """`Water` at a file that has `water` is a typo, not a second habit."""
        for name in ("Water", "WATER", "wAtEr"):
            with self.assertRaises(ValueError, msg=name) as raised:
                markdown.add_definition(SPEC_EXAMPLE, name)
            # The spelling that already exists, not the one just typed: that is
            # what makes the refusal actionable.
            self.assertEqual("habit 'water' is already defined", str(raised.exception))

    def test_names_the_existing_spelling_whichever_way_round_it_is(self):
        source = markdown.add_definition(SPEC_EXAMPLE, "Yoga")
        with self.assertRaises(ValueError) as raised:
            markdown.add_definition(source, "yoga")
        self.assertEqual("habit 'Yoga' is already defined", str(raised.exception))

    def test_a_name_that_only_shares_a_prefix_is_still_a_new_habit(self):
        result = markdown.add_definition(SPEC_EXAMPLE, "Water intake")
        self.assertIn("- Water intake\n", result)

    def test_reading_still_matches_names_exactly(self):
        """Only creating folds case; nothing that reads the file does."""
        source = "## Definitions\n\n- water\n- Water\n\n## Log\n\n### 2026-08-21\n\n- Water: 3\n"
        parsed = markdown.parse(source)
        self.assertEqual(["water", "Water"], [d.name for d in parsed.definitions])
        self.assertEqual(0, parsed.count_on("2026-08-21", "water"))
        self.assertEqual(3, parsed.count_on("2026-08-21", "Water"))

    def test_refuses_a_name_spec_forbids(self):
        for name in ("", "  ", "a:b", "a|b"):
            with self.assertRaises(ValueError):
                markdown.add_definition(SPEC_EXAMPLE, name)

    def test_defines_a_habit_that_only_had_log_entries(self):
        source = markdown.increment(SPEC_EXAMPLE, "stretch", "2026-08-21")
        result = markdown.add_definition(source, "stretch")
        parsed = markdown.parse(result)
        self.assertIsNotNone(parsed.definition("stretch"))
        self.assertEqual({"2026-08-21": 1}, parsed.history("stretch"))

    def test_creates_a_missing_definitions_heading_above_the_log(self):
        source = "# Habits\n\n## Log\n\n### 2026-08-21\n\n- water: 5\n"
        result = markdown.add_definition(source, "water")
        self.assertEqual(
            "# Habits\n\n## Definitions\n\n- water\n\n## Log\n\n### 2026-08-21\n\n- water: 5\n",
            result,
        )

    def test_creates_a_missing_definitions_heading_at_the_end_without_a_log(self):
        source = "# Habits\n\nnotes I keep here\n"
        result = markdown.add_definition(source, "water")
        self.assertTrue(result.startswith(source))
        self.assertIn("## Definitions\n\n- water\n", result)

    def test_seeds_a_blank_file(self):
        result = markdown.add_definition("", "water")
        self.assertEqual("## Definitions\n\n- water\n", result)

    def test_fills_an_empty_definitions_section(self):
        source = "# Habits\n\n## Definitions\n\n## Log\n"
        result = markdown.add_definition(source, "water")
        self.assertEqual("# Habits\n\n## Definitions\n\n- water\n\n## Log\n", result)

    def test_keeps_the_habit_list_together_when_the_section_has_prose(self):
        source = "## Definitions\n\n- water\n\nA note about my habits.\n\n## Log\n"
        result = markdown.add_definition(source, "read")
        self.assertIn("- water\n- read\n\nA note about my habits.", result)

    def test_only_the_first_definitions_section_is_written_to(self):
        source = ("## Definitions\n\n- water\n\n## Log\n\n### 2026-08-21\n\n"
                  "- water: 1\n\n## Definitions\n\n- from-a-sync-conflict\n")
        result = markdown.add_definition(source, "read")
        self.assertIn("- water\n- read\n", result)
        self.assertIn("- from-a-sync-conflict", result)

    def test_preserves_everything_it_does_not_understand(self):
        result = markdown.add_definition(PreservationTest.MESSY, "stretch")
        for line in ("tags: [habits]", "<!-- synced from the phone -->",
                     "Some prose the user typed. Do not touch.",
                     "- read | goal: lots", "- broken: name",
                     "- this looks like a bullet but is not a habit line"):
            self.assertIn(line, result)
        # After the last bullet of the section, malformed ones included.
        self.assertIn("- exercise\n- stretch\n", result)

    def test_keeps_carriage_returns_on_a_crlf_file(self):
        source = "# Habits\r\n\r\n## Definitions\r\n\r\n- water | goal: 8\r\n"
        result = markdown.add_definition(source, "read")
        self.assertIn("- read\r\n", result)
        self.assertEqual(source.count("\r\n") + 1, result.count("\r\n"))

    def test_keeps_a_file_without_a_trailing_newline(self):
        result = markdown.add_definition("## Definitions\n\n- water", "read")
        self.assertEqual("## Definitions\n\n- water\n- read", result)


class ValidateGoalTest(unittest.TestCase):
    """SPEC's `| goal: <positive integer>`, and what a user might type at it."""

    def test_no_goal_stays_no_goal(self):
        self.assertIsNone(markdown.validate_goal(None))

    def test_accepts_an_integer(self):
        self.assertEqual(8, markdown.validate_goal(8))

    def test_accepts_the_digits_a_user_typed(self):
        self.assertEqual(8, markdown.validate_goal("8"))
        self.assertEqual(8, markdown.validate_goal("  8 "))

    def test_refuses_something_that_is_not_a_number(self):
        for raw in ("", "   ", "abc", "8.5", "8 times", "eight", "-", "١٢٣"):
            with self.assertRaises(ValueError, msg=raw) as raised:
                markdown.validate_goal(raw)
            self.assertIn("positive whole number", str(raised.exception))

    def test_refuses_zero_by_pointing_at_the_alternative(self):
        for raw in (0, "0"):
            with self.assertRaises(ValueError) as raised:
                markdown.validate_goal(raw)
            self.assertIn("leave it out", str(raised.exception))

    def test_refuses_a_negative_goal(self):
        for raw in (-1, "-1"):
            with self.assertRaises(ValueError):
                markdown.validate_goal(raw)

    def test_a_boolean_is_not_a_goal_of_one(self):
        """bool is an int in Python, and `True` is not "once a day"."""
        with self.assertRaises(ValueError):
            markdown.validate_goal(True)

    def test_clearable_reads_zero_as_no_goal_at_all(self):
        """Editing a goal, 0 is the request `add` had to refuse: take it off."""
        for raw in (0, "0", " 0 ", "00"):
            self.assertIsNone(markdown.validate_goal(raw, clearable=True), msg=repr(raw))

    def test_clearable_reads_an_emptied_field_as_no_goal(self):
        for raw in ("", "   ", "\t"):
            self.assertIsNone(markdown.validate_goal(raw, clearable=True), msg=repr(raw))

    def test_clearable_changes_nothing_else_about_the_rule(self):
        self.assertEqual(8, markdown.validate_goal("8", clearable=True))
        for raw in ("abc", "8.5", "-1", -1, True, "١٢٣"):
            with self.assertRaises(ValueError, msg=repr(raw)):
                markdown.validate_goal(raw, clearable=True)

    def test_an_empty_goal_is_still_refused_when_it_cannot_clear(self):
        """`add water --goal ""` is a goal that was meant and not finished."""
        with self.assertRaises(ValueError) as raised:
            markdown.validate_goal("")
        self.assertIn("positive whole number", str(raised.exception))


class AddDefinitionGoalTest(unittest.TestCase):
    """`habitgrid add water --goal 8`: SPEC's grammar, written canonically."""

    def test_writes_the_spec_grammar(self):
        result = markdown.add_definition(SPEC_EXAMPLE, "pushups", 20)
        self.assertIn("- read | goal: 1\n- pushups | goal: 20\n", result)

    def test_the_goal_parses_back(self):
        parsed = markdown.parse(markdown.add_definition(SPEC_EXAMPLE, "pushups", 20))
        self.assertEqual(20, parsed.definition("pushups").goal)

    def test_digits_and_integers_write_the_same_line(self):
        self.assertEqual(markdown.add_definition(SPEC_EXAMPLE, "pushups", 20),
                         markdown.add_definition(SPEC_EXAMPLE, "pushups", "20"))

    def test_no_goal_writes_a_bare_bullet(self):
        result = markdown.add_definition(SPEC_EXAMPLE, "stretch", None)
        self.assertIn("- stretch\n", result)
        self.assertIsNone(markdown.parse(result).definition("stretch").goal)

    def test_a_refused_goal_writes_nothing_at_all(self):
        for goal in ("abc", 0, -1, ""):
            with self.assertRaises(ValueError, msg=str(goal)):
                markdown.add_definition(SPEC_EXAMPLE, "pushups", goal)

    def test_a_refused_goal_is_refused_before_a_duplicate_name_is(self):
        """Both are ValueError, so the order only matters for the message."""
        with self.assertRaises(ValueError) as raised:
            markdown.add_definition(SPEC_EXAMPLE, "water", "nope")
        self.assertIn("positive whole number", str(raised.exception))

    def test_keeps_carriage_returns_on_a_crlf_file(self):
        source = "# Habits\r\n\r\n## Definitions\r\n\r\n- water | goal: 8\r\n"
        result = markdown.add_definition(source, "pushups", 20)
        self.assertIn("- pushups | goal: 20\r\n", result)
        self.assertEqual(source.count("\r\n") + 1, result.count("\r\n"))

    def test_a_goal_survives_into_a_new_definitions_section(self):
        result = markdown.add_definition("", "water", 8)
        self.assertEqual("## Definitions\n\n- water | goal: 8\n", result)


class SetGoalTest(unittest.TestCase):
    """`habitgrid goal water 12`: the goal moves, the rest of the line does not."""

    # A file written by hand rather than by us: an indented bullet, a tab, a
    # doubled space inside a name, and a goal spelled with its own spacing.
    HANDWRITTEN = (
        "## Definitions\n"
        "\n"
        "-   Morning  Café  |  goal:  3\n"
        "-\tread\n"
        "\n"
        "## Log\n"
    )

    def test_changes_an_existing_goal(self):
        result = markdown.set_goal(SPEC_EXAMPLE, "water", 12)
        self.assertIn("- water | goal: 12\n", result)
        self.assertEqual(12, markdown.parse(result).definition("water").goal)

    def test_changes_nothing_but_the_line_it_edits(self):
        result = markdown.set_goal(SPEC_EXAMPLE, "water", 12)
        before = SPEC_EXAMPLE.split("\n")
        after = result.split("\n")
        self.assertEqual(len(before), len(after))
        differing = [i for i, (a, b) in enumerate(zip(before, after)) if a != b]
        self.assertEqual(1, len(differing), "exactly one line should change")

    def test_accepts_the_digits_a_user_typed(self):
        self.assertEqual(markdown.set_goal(SPEC_EXAMPLE, "water", 12),
                         markdown.set_goal(SPEC_EXAMPLE, "water", "12"))

    def test_gives_a_goal_to_a_habit_that_had_none(self):
        result = markdown.set_goal(SPEC_EXAMPLE, "exercise", 2)
        self.assertIn("- exercise | goal: 2\n", result)
        self.assertEqual(2, markdown.parse(result).definition("exercise").goal)

    def test_takes_a_goal_away(self):
        result = markdown.set_goal(SPEC_EXAMPLE, "water", 0)
        self.assertIn("- water\n", result)
        self.assertNotIn("goal: 8", result)
        self.assertIsNone(markdown.parse(result).definition("water").goal)

    def test_zero_an_empty_field_and_none_all_mean_the_same_thing(self):
        cleared = markdown.set_goal(SPEC_EXAMPLE, "water", 0)
        for raw in ("0", "", "   ", None):
            self.assertEqual(cleared, markdown.set_goal(SPEC_EXAMPLE, "water", raw),
                             msg=repr(raw))

    def test_a_cleared_habit_keeps_every_logged_count(self):
        result = markdown.set_goal(SPEC_EXAMPLE, "water", 0)
        self.assertEqual({"2026-08-21": 5, "2026-08-20": 8},
                         markdown.parse(result).history("water"))

    def test_setting_the_goal_a_habit_already_has_changes_nothing(self):
        self.assertEqual(SPEC_EXAMPLE, markdown.set_goal(SPEC_EXAMPLE, "water", 8))

    def test_clearing_a_habit_that_has_no_goal_changes_nothing(self):
        self.assertEqual(SPEC_EXAMPLE, markdown.set_goal(SPEC_EXAMPLE, "exercise", 0))

    def test_setting_and_clearing_round_trips_byte_for_byte(self):
        """A goal changed and changed back leaves the file as it was found."""
        changed = markdown.set_goal(SPEC_EXAMPLE, "water", 12)
        self.assertEqual(SPEC_EXAMPLE, markdown.set_goal(changed, "water", 8))

    def test_a_goal_added_to_a_goalless_habit_can_be_taken_off_again(self):
        added = markdown.set_goal(SPEC_EXAMPLE, "exercise", 2)
        self.assertEqual(SPEC_EXAMPLE, markdown.set_goal(added, "exercise", 0))

    def test_a_goal_taken_off_can_be_put_back(self):
        cleared = markdown.set_goal(SPEC_EXAMPLE, "water", 0)
        self.assertEqual(SPEC_EXAMPLE, markdown.set_goal(cleared, "water", 8))

    def test_keeps_the_names_own_spelling_and_spacing(self):
        result = markdown.set_goal(self.HANDWRITTEN, "Morning  Café", 9)
        # The bullet's indentation and the doubled space inside the name are
        # the user's; only what the pipe introduces is rewritten canonically.
        self.assertIn("-   Morning  Café | goal: 9\n", result)
        self.assertEqual(9, markdown.parse(result).definition("Morning  Café").goal)

    def test_keeps_a_tab_between_the_bullet_and_the_name(self):
        result = markdown.set_goal(self.HANDWRITTEN, "read", 2)
        self.assertIn("-\tread | goal: 2\n", result)

    def test_clearing_leaves_the_name_exactly_as_it_was(self):
        result = markdown.set_goal(self.HANDWRITTEN, "Morning  Café", 0)
        self.assertIn("-   Morning  Café\n", result)

    def test_never_folds_case(self):
        """`Water` is a different habit to this parser, as it is everywhere."""
        with self.assertRaises(ValueError):
            markdown.set_goal(SPEC_EXAMPLE, "Water", 3)

    def test_refuses_a_habit_that_is_not_defined(self):
        with self.assertRaises(ValueError) as raised:
            markdown.set_goal(SPEC_EXAMPLE, "stretch", 3)
        self.assertIn("not defined", str(raised.exception))

    def test_a_logged_but_undefined_habit_is_not_defined(self):
        source = markdown.increment(SPEC_EXAMPLE, "stretch", "2026-08-21")
        with self.assertRaises(ValueError):
            markdown.set_goal(source, "stretch", 3)

    def test_refuses_a_name_spec_forbids(self):
        for name in ("", "  ", "a:b", "a|b"):
            with self.assertRaises(ValueError, msg=name):
                markdown.set_goal(SPEC_EXAMPLE, name, 3)

    def test_refuses_a_goal_that_is_not_a_positive_whole_number(self):
        for goal in ("abc", "8.5", "-1", -1, True):
            with self.assertRaises(ValueError, msg=repr(goal)) as raised:
                markdown.set_goal(SPEC_EXAMPLE, "water", goal)
            self.assertIn("positive whole number", str(raised.exception))

    def test_a_refused_goal_is_refused_before_an_unknown_habit_is(self):
        """Both are ValueError, so the order only matters for the message."""
        with self.assertRaises(ValueError) as raised:
            markdown.set_goal(SPEC_EXAMPLE, "stretch", "nope")
        self.assertIn("positive whole number", str(raised.exception))

    def test_only_the_first_duplicate_definition_changes(self):
        source = "## Definitions\n\n- water | goal: 8\n- read\n- water | goal: 2\n\n## Log\n"
        result = markdown.set_goal(source, "water", 5)
        self.assertEqual(
            "## Definitions\n\n- water | goal: 5\n- read\n- water | goal: 2\n\n## Log\n",
            result,
        )

    def test_only_the_first_definitions_section_is_written_to(self):
        source = ("## Definitions\n\n- water | goal: 8\n\n## Log\n\n### 2026-08-21\n\n"
                  "- water: 1\n\n## Definitions\n\n- from-a-sync-conflict\n")
        with self.assertRaises(ValueError):
            markdown.set_goal(source, "from-a-sync-conflict", 3)
        result = markdown.set_goal(source, "water", 3)
        self.assertIn("- water | goal: 3\n", result)
        self.assertIn("- from-a-sync-conflict", result)

    def test_preserves_everything_it_does_not_understand(self):
        result = markdown.set_goal(PreservationTest.MESSY, "water", 3)
        for line in ("tags: [habits]", "<!-- synced from the phone -->",
                     "Some prose the user typed. Do not touch.",
                     "- read | goal: lots", "- broken: name",
                     "- this looks like a bullet but is not a habit line",
                     "- water: 5", "- water: 99", "- water: 1000"):
            self.assertIn(line, result)
        self.assertEqual(3, markdown.parse(result).definition("water").goal)

    def test_keeps_carriage_returns_on_a_crlf_file(self):
        source = "# Habits\r\n\r\n## Definitions\r\n\r\n- water | goal: 8\r\n- read\r\n"
        result = markdown.set_goal(source, "water", 12)
        self.assertIn("- water | goal: 12\r\n", result)
        self.assertEqual(source.count("\r\n"), result.count("\r\n"))

    def test_keeps_carriage_returns_when_a_goal_is_added(self):
        source = "## Definitions\r\n\r\n- read\r\n"
        result = markdown.set_goal(source, "read", 2)
        self.assertEqual("## Definitions\r\n\r\n- read | goal: 2\r\n", result)

    def test_keeps_carriage_returns_when_a_goal_is_cleared(self):
        source = "## Definitions\r\n\r\n- water | goal: 8\r\n"
        result = markdown.set_goal(source, "water", 0)
        self.assertEqual("## Definitions\r\n\r\n- water\r\n", result)

    def test_keeps_a_file_without_a_trailing_newline(self):
        result = markdown.set_goal("## Definitions\n\n- water | goal: 8", "water", 3)
        self.assertEqual("## Definitions\n\n- water | goal: 3", result)

    def test_a_habit_keeps_its_place_in_the_list(self):
        """Retargeting is not deleting and re-adding: the chips must not move."""
        result = markdown.set_goal(SPEC_EXAMPLE, "water", 0)
        self.assertEqual(["water", "exercise", "read"],
                         [d.name for d in markdown.parse(result).definitions])


class RenameDefinitionTest(unittest.TestCase):
    """`habitgrid rename water hydrate`: the name moves and the history with it."""

    # The same handwritten file `set_goal` is tested against, with log lines
    # that carry their own spacing: a rename touches both sections, so both
    # have to come back with everything but the name untouched.
    HANDWRITTEN = (
        "## Definitions\n"
        "\n"
        "-   Morning  Café  |  goal:  3\n"
        "-\tread\n"
        "\n"
        "## Log\n"
        "\n"
        "### 2026-08-21\n"
        "\n"
        "-  Morning  Café :  2\n"
        "-\tread: 1\n"
    )

    def test_renames_the_definition_line(self):
        result = markdown.rename_definition(SPEC_EXAMPLE, "water", "hydrate")
        self.assertIn("- hydrate | goal: 8\n", result)
        self.assertEqual(["hydrate", "exercise", "read"],
                         [d.name for d in markdown.parse(result).definitions])

    def test_the_history_follows_the_name(self):
        result = markdown.rename_definition(SPEC_EXAMPLE, "water", "hydrate")
        parsed = markdown.parse(result)
        self.assertEqual({"2026-08-21": 5, "2026-08-20": 8}, parsed.history("hydrate"))
        self.assertEqual({}, parsed.history("water"), "and nothing is left behind")

    def test_changes_nothing_but_the_lines_that_carried_the_name(self):
        result = markdown.rename_definition(SPEC_EXAMPLE, "water", "hydrate")
        before = SPEC_EXAMPLE.split("\n")
        after = result.split("\n")
        self.assertEqual(len(before), len(after))
        differing = [i for i, (a, b) in enumerate(zip(before, after)) if a != b]
        self.assertEqual(3, len(differing), "the definition and its two log lines")

    def test_keeps_the_goal_parts_own_spacing(self):
        result = markdown.rename_definition(self.HANDWRITTEN, "Morning  Café", "Evening Café")
        self.assertIn("-   Evening Café  |  goal:  3\n", result)
        self.assertEqual(3, markdown.parse(result).definition("Evening Café").goal)

    def test_keeps_the_bullets_indentation_and_a_tab(self):
        result = markdown.rename_definition(self.HANDWRITTEN, "read", "reading")
        self.assertIn("-\treading\n", result)
        self.assertIn("-\treading: 1\n", result)

    def test_keeps_a_log_lines_own_spacing_around_the_colon(self):
        result = markdown.rename_definition(self.HANDWRITTEN, "Morning  Café", "Evening Café")
        self.assertIn("-  Evening Café :  2\n", result)
        self.assertEqual(2, markdown.parse(result).count_on("2026-08-21", "Evening Café"))

    def test_keeps_carriage_returns_on_a_crlf_file(self):
        source = ("# Habits\r\n\r\n## Definitions\r\n\r\n- water | goal: 8\r\n"
                  "\r\n## Log\r\n\r\n### 2026-08-21\r\n\r\n- water: 5\r\n")
        result = markdown.rename_definition(source, "water", "hydrate")
        self.assertIn("- hydrate | goal: 8\r\n", result)
        self.assertIn("- hydrate: 5\r\n", result)
        self.assertEqual(source.count("\r\n"), result.count("\r\n"))

    def test_keeps_a_file_without_a_trailing_newline(self):
        source = "## Definitions\n\n- water\n\n## Log\n\n### 2026-08-21\n\n- water: 5"
        result = markdown.rename_definition(source, "water", "hydrate")
        self.assertEqual("## Definitions\n\n- hydrate\n\n## Log\n\n### 2026-08-21\n\n- hydrate: 5",
                         result)

    def test_trims_the_new_name_before_writing_it(self):
        result = markdown.rename_definition(SPEC_EXAMPLE, "water", "  hydrate  ")
        self.assertIn("- hydrate | goal: 8\n", result)
        self.assertIn("- hydrate: 5\n", result)

    def test_refuses_a_new_name_spec_forbids(self):
        for name in ("", "  ", "a:b", "a|b"):
            with self.assertRaises(ValueError, msg=name):
                markdown.rename_definition(SPEC_EXAMPLE, "water", name)

    def test_refuses_a_new_name_that_would_span_two_lines(self):
        with self.assertRaises(ValueError) as raised:
            markdown.rename_definition(SPEC_EXAMPLE, "water", "hydrate\n- exercise")
        self.assertIn("single line", str(raised.exception))

    def test_the_message_for_a_forbidden_name_is_the_one_add_gives(self):
        with self.assertRaises(ValueError) as raised:
            markdown.rename_definition(SPEC_EXAMPLE, "water", "goal: 8")
        self.assertIn("must not contain", str(raised.exception))

    def test_refuses_an_old_name_that_is_not_defined(self):
        with self.assertRaises(ValueError) as raised:
            markdown.rename_definition(SPEC_EXAMPLE, "stretch", "reach")
        self.assertIn("not defined", str(raised.exception))

    def test_a_logged_but_undefined_habit_is_not_defined(self):
        source = markdown.increment(SPEC_EXAMPLE, "stretch", "2026-08-21")
        with self.assertRaises(ValueError):
            markdown.rename_definition(source, "stretch", "reach")

    def test_refuses_a_collision_naming_the_spelling_that_exists(self):
        with self.assertRaises(ValueError) as raised:
            markdown.rename_definition(SPEC_EXAMPLE, "water", "read")
        self.assertEqual("habit 'read' is already defined", str(raised.exception))

    def test_refuses_a_collision_that_differs_only_in_case(self):
        """Merging two histories is the harm; the message names the survivor."""
        for name in ("Read", "READ", "rEaD"):
            with self.assertRaises(ValueError, msg=name) as raised:
                markdown.rename_definition(SPEC_EXAMPLE, "water", name)
            self.assertEqual("habit 'read' is already defined", str(raised.exception))

    def test_names_the_existing_spelling_whichever_way_round_it_is(self):
        source = markdown.add_definition(SPEC_EXAMPLE, "Yoga")
        with self.assertRaises(ValueError) as raised:
            markdown.rename_definition(source, "water", "yoga")
        self.assertEqual("habit 'Yoga' is already defined", str(raised.exception))

    def test_a_case_only_rename_is_allowed_and_the_log_follows_it(self):
        """`Water` -> `water` is the repair the case check most often blocks."""
        result = markdown.rename_definition(SPEC_EXAMPLE, "water", "Water")
        parsed = markdown.parse(result)
        self.assertEqual("Water", parsed.definitions[0].name)
        self.assertEqual({"2026-08-21": 5, "2026-08-20": 8}, parsed.history("Water"))
        self.assertEqual({}, parsed.history("water"))

    def test_a_case_only_rename_still_refuses_a_genuinely_separate_habit(self):
        source = markdown.add_definition(SPEC_EXAMPLE, "Water intake")
        with self.assertRaises(ValueError):
            markdown.rename_definition(source, "Water intake", "water")

    def test_a_name_that_only_shares_a_prefix_is_a_rename_not_a_collision(self):
        result = markdown.rename_definition(SPEC_EXAMPLE, "water", "water intake")
        self.assertIn("- water intake | goal: 8\n", result)
        self.assertIn("- water intake: 5\n", result)

    def test_renaming_a_habit_to_its_own_name_changes_nothing(self):
        self.assertEqual(SPEC_EXAMPLE, markdown.rename_definition(SPEC_EXAMPLE, "water", "water"))

    def test_a_new_name_that_only_differs_by_whitespace_is_the_same_no_op(self):
        self.assertEqual(SPEC_EXAMPLE,
                         markdown.rename_definition(SPEC_EXAMPLE, "water", "  water  "))

    def test_a_duplicate_definition_of_the_old_name_refuses_the_rename(self):
        """Renaming around a sync conflict's copy would split one habit in two."""
        source = ("## Definitions\n\n- water | goal: 8\n- read\n- water\n\n"
                  "## Log\n\n### 2026-08-21\n\n- water: 5\n")
        with self.assertRaises(ValueError) as raised:
            markdown.rename_definition(source, "water", "hydrate")
        self.assertEqual(
            "habit 'water' is defined more than once"
            " -- remove the duplicate line first",
            str(raised.exception),
        )

    def test_every_matching_log_line_migrates_duplicates_included(self):
        result = markdown.rename_definition(PreservationTest.MESSY, "water", "hydrate")
        for line in ("- hydrate: 5", "- hydrate: 99", "- hydrate: 1000", "- hydrate: 8"):
            self.assertIn(line, result)
        self.assertNotIn("- water:", result, "no log line may still carry the old name")

    def test_preserves_everything_it_does_not_understand(self):
        result = markdown.rename_definition(PreservationTest.MESSY, "water", "hydrate")
        for line in ("tags: [habits]", "<!-- synced from the phone -->",
                     "Some prose the user typed. Do not touch.",
                     "- read | goal: lots", "- broken: name",
                     "- this looks like a bullet but is not a habit line",
                     "- exercise: lots", "> a quote inside the day"):
            self.assertIn(line, result)

    def test_only_the_first_definitions_section_is_written_to(self):
        source = ("## Definitions\n\n- water\n\n## Log\n\n### 2026-08-21\n\n"
                  "- water: 1\n\n## Definitions\n\n- from-a-sync-conflict\n")
        with self.assertRaises(ValueError):
            markdown.rename_definition(source, "from-a-sync-conflict", "sorted")
        result = markdown.rename_definition(source, "water", "hydrate")
        self.assertIn("- hydrate\n", result)
        self.assertIn("- from-a-sync-conflict", result)

    def test_a_habit_keeps_its_place_in_the_list(self):
        """A rename is not a delete-and-re-add: the chips must not move."""
        result = markdown.rename_definition(SPEC_EXAMPLE, "exercise", "workout")
        self.assertEqual(["water", "workout", "read"],
                         [d.name for d in markdown.parse(result).definitions])

    def test_renaming_there_and_back_round_trips_byte_for_byte(self):
        there = markdown.rename_definition(SPEC_EXAMPLE, "water", "hydrate")
        self.assertEqual(SPEC_EXAMPLE, markdown.rename_definition(there, "hydrate", "water"))

    def test_the_history_reads_identically_under_the_new_name(self):
        before = markdown.parse(SPEC_EXAMPLE).history("water")
        after = markdown.parse(
            markdown.rename_definition(SPEC_EXAMPLE, "water", "hydrate")).history("hydrate")
        self.assertEqual(before, after)

    def test_adopts_log_entries_that_already_stood_under_the_new_name(self):
        """SPEC: `- N: 4` bullets predating the rename become its history."""
        source = markdown.increment(SPEC_EXAMPLE, "hydrate", "2026-08-19")
        result = markdown.rename_definition(source, "water", "hydrate")
        self.assertEqual({"2026-08-21": 5, "2026-08-20": 8, "2026-08-19": 1},
                         markdown.parse(result).history("hydrate"))

    def test_a_malformed_count_line_is_not_touched(self):
        source = ("## Definitions\n\n- water\n\n## Log\n\n### 2026-08-21\n\n"
                  "- water: lots\n- water: 5\n")
        result = markdown.rename_definition(source, "water", "hydrate")
        self.assertIn("- water: lots\n", result, "never this habit's history")
        self.assertIn("- hydrate: 5\n", result)


class RemoveDefinitionTest(unittest.TestCase):
    """Deleting a habit: the definition goes, every logged count stays."""

    def test_drops_the_definition_line(self):
        result = markdown.remove_definition(SPEC_EXAMPLE, "exercise")
        self.assertEqual(["water", "read"],
                         [d.name for d in markdown.parse(result).definitions])
        self.assertNotIn("- exercise\n", result)

    def test_keeps_every_logged_count(self):
        result = markdown.remove_definition(SPEC_EXAMPLE, "exercise")
        self.assertIn("- exercise: 1", result)
        self.assertEqual(1, markdown.parse(result).count_on("2026-08-21", "exercise"))

    def test_changes_nothing_but_the_line_it_removes(self):
        result = markdown.remove_definition(SPEC_EXAMPLE, "exercise")
        before = SPEC_EXAMPLE.split("\n")
        after = result.split("\n")
        self.assertEqual(len(before) - 1, len(after))
        for line in after:
            self.assertIn(line, before)

    def test_removes_a_habit_that_carries_a_goal(self):
        result = markdown.remove_definition(SPEC_EXAMPLE, "water")
        self.assertNotIn("- water | goal: 8", result)
        self.assertIn("- water: 5", result)  # the log is untouched

    def test_add_then_remove_round_trips_byte_for_byte(self):
        for name, goal in (("stretch", None), ("pushups", 20)):
            added = markdown.add_definition(SPEC_EXAMPLE, name, goal)
            self.assertEqual(SPEC_EXAMPLE, markdown.remove_definition(added, name))

    def test_round_trips_the_last_habit_of_a_section(self):
        """The blank lines around a lone bullet must not double up."""
        source = "# Habits\n\n## Definitions\n\n## Log\n"
        added = markdown.add_definition(source, "water")
        self.assertEqual("# Habits\n\n## Definitions\n\n- water\n\n## Log\n", added)
        self.assertEqual(source, markdown.remove_definition(added, "water"))

    def test_never_leaves_two_blank_lines_where_there_was_one(self):
        source = "## Definitions\n\n- water\n\n- read\n\n- yoga\n\n## Log\n"
        result = markdown.remove_definition(source, "read")
        self.assertEqual("## Definitions\n\n- water\n\n- yoga\n\n## Log\n", result)

    def test_refuses_a_habit_that_is_not_defined(self):
        with self.assertRaises(ValueError) as raised:
            markdown.remove_definition(SPEC_EXAMPLE, "stretch")
        self.assertIn("not defined", str(raised.exception))

    def test_a_logged_but_undefined_habit_is_not_defined(self):
        source = markdown.increment(SPEC_EXAMPLE, "stretch", "2026-08-21")
        with self.assertRaises(ValueError):
            markdown.remove_definition(source, "stretch")

    def test_a_different_case_is_a_different_habit(self):
        with self.assertRaises(ValueError):
            markdown.remove_definition(SPEC_EXAMPLE, "Water")

    def test_refuses_a_name_spec_forbids(self):
        for name in ("", "  ", "a:b", "a|b"):
            with self.assertRaises(ValueError):
                markdown.remove_definition(SPEC_EXAMPLE, name)

    def test_only_the_first_duplicate_definition_goes(self):
        source = "## Definitions\n\n- water\n- read\n- water\n\n## Log\n"
        result = markdown.remove_definition(source, "water")
        self.assertEqual("## Definitions\n\n- read\n- water\n\n## Log\n", result)

    def test_only_the_first_definitions_section_is_written_to(self):
        source = ("## Definitions\n\n- water\n\n## Log\n\n### 2026-08-21\n\n"
                  "- water: 1\n\n## Definitions\n\n- from-a-sync-conflict\n")
        with self.assertRaises(ValueError):
            markdown.remove_definition(source, "from-a-sync-conflict")
        result = markdown.remove_definition(source, "water")
        self.assertIn("- from-a-sync-conflict", result)
        self.assertIn("- water: 1", result)

    def test_preserves_everything_it_does_not_understand(self):
        result = markdown.remove_definition(PreservationTest.MESSY, "exercise")
        for line in ("tags: [habits]", "<!-- synced from the phone -->",
                     "Some prose the user typed. Do not touch.",
                     "- read | goal: lots", "- broken: name",
                     "- this looks like a bullet but is not a habit line",
                     "- exercise: lots"):
            self.assertIn(line, result)
        self.assertEqual(["water"], [d.name for d in markdown.parse(result).definitions])

    def test_keeps_carriage_returns_on_a_crlf_file(self):
        source = "# Habits\r\n\r\n## Definitions\r\n\r\n- water | goal: 8\r\n- read\r\n"
        result = markdown.remove_definition(source, "read")
        self.assertEqual(source.count("\r\n") - 1, result.count("\r\n"))
        self.assertIn("- water | goal: 8\r\n", result)
        self.assertNotIn("- read", result)

    def test_keeps_a_file_without_a_trailing_newline(self):
        result = markdown.remove_definition("## Definitions\n\n- water\n- read", "read")
        self.assertEqual("## Definitions\n\n- water", result)

    def test_a_removed_habit_can_be_added_back_with_its_history(self):
        removed = markdown.remove_definition(SPEC_EXAMPLE, "water")
        restored = markdown.add_definition(removed, "water", 8)
        parsed = markdown.parse(restored)
        self.assertEqual(8, parsed.definition("water").goal)
        self.assertEqual({"2026-08-21": 5, "2026-08-20": 8}, parsed.history("water"))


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

    def test_exclusive_create_refuses_file_that_appeared_concurrently(self):
        expected_absent = markdown.read_snapshot(self.path)
        self.assertIsNone(expected_absent.text)
        markdown.write_atomically(self.path, "external note\n")

        with self.assertRaises(markdown.ConcurrentModificationError):
            markdown.write_atomically(self.path, "seed\n", expected=expected_absent)

        self.assertEqual("external note\n", markdown.read_text(self.path))
        self.assertEqual(["Habits.md"], os.listdir(self.directory))

    def test_revalidation_rejects_concurrent_content_change(self):
        markdown.write_atomically(self.path, SPEC_EXAMPLE)
        stale_snapshot = markdown.read_snapshot(self.path)

        # Simulate Obsidian saving a note into the same file before we write.
        with open(self.path, "w", encoding="utf-8") as handle:
            handle.write(SPEC_EXAMPLE + "\n<!-- obsidian edit -->\n")

        with self.assertRaises(markdown.ConcurrentModificationError):
            markdown.write_atomically(self.path, "stale overwrite\n", expected=stale_snapshot)

        self.assertIn("<!-- obsidian edit -->", markdown.read_text(self.path))
        self.assertEqual(["Habits.md"], os.listdir(self.directory))

    def test_revalidation_rejects_concurrent_inode_replacement(self):
        markdown.write_atomically(self.path, SPEC_EXAMPLE)
        stale_snapshot = markdown.read_snapshot(self.path)

        # Even an identical-content atomic replace changes the file's inode.
        markdown.write_atomically(self.path, SPEC_EXAMPLE)

        with self.assertRaises(markdown.ConcurrentModificationError):
            markdown.write_atomically(self.path, "new\n", expected=stale_snapshot)

        self.assertEqual(SPEC_EXAMPLE, markdown.read_text(self.path))
        self.assertEqual(["Habits.md"], os.listdir(self.directory))

    def test_mutate_file_reloads_and_reapplies_after_external_change(self):
        markdown.write_atomically(self.path, SPEC_EXAMPLE)
        injected = {"done": False}

        def transform_with_race(text: str) -> str:
            if not injected["done"]:
                injected["done"] = True
                # Simulate an external save landing after read and before replace.
                markdown.write_atomically(
                    self.path, text + "\n<!-- concurrent obsidian note -->\n"
                )
            return markdown.increment(text, "water", "2026-08-21")

        result = markdown.mutate_file(self.path, "2026-08-21", transform_with_race)
        self.assertIn("<!-- concurrent obsidian note -->", result)
        self.assertIn("- water: 6", result)
        self.assertEqual(result, markdown.read_text(self.path))
        self.assertEqual(["Habits.md"], os.listdir(self.directory))

    def test_mutate_file_reports_conflict_when_external_edits_never_stop(self):
        markdown.write_atomically(self.path, SPEC_EXAMPLE)
        counter = {"n": 0}

        def always_raced(text: str) -> str:
            counter["n"] += 1
            markdown.write_atomically(self.path, f"{SPEC_EXAMPLE}\n<!-- edit {counter['n']} -->\n")
            return markdown.increment(text, "water", "2026-08-21")

        with self.assertRaises(markdown.ConcurrentModificationError):
            markdown.mutate_file(self.path, "2026-08-21", always_raced, max_retries=2)

        self.assertIn("<!-- edit 2 -->", markdown.read_text(self.path))
        self.assertEqual(5, markdown.parse(markdown.read_text(self.path)).count_on("2026-08-21", "water"))

    def test_ensure_seeded_preserves_file_that_appeared_before_exclusive_create(self):
        original_write = markdown.write_atomically

        def raced_write(path: str, text: str, expected=None):
            if expected is not None and expected.text is None:
                original_write(path, "already synced from phone\n")
            return original_write(path, text, expected=expected)

        markdown.write_atomically = raced_write
        try:
            returned = markdown.ensure_seeded(self.path, "2026-08-21")
        finally:
            markdown.write_atomically = original_write

        self.assertEqual("already synced from phone\n", returned)
        self.assertEqual("already synced from phone\n", markdown.read_text(self.path))


class ExpandPathTest(unittest.TestCase):
    def test_expands_a_leading_tilde(self):
        self.assertEqual("/home/someone/Habits.md",
                         markdown.expand_path("~/Habits.md", home="/home/someone"))

    def test_leaves_an_absolute_path_alone(self):
        self.assertEqual("/tmp/Habits.md", markdown.expand_path("/tmp/Habits.md", home="/x"))


class MoveDefinitionTest(unittest.TestCase):
    def test_moves_right_and_left_preserving_goals_and_log(self):
        moved = markdown.move_definition(SPEC_EXAMPLE, "water", "right")
        self.assertEqual(["exercise", "water", "read"],
                         [d.name for d in markdown.parse(moved).definitions])
        self.assertIn("- exercise\n- water | goal: 8\n- read | goal: 1\n", moved)
        back = markdown.move_definition(moved, "water", "left")
        self.assertEqual(SPEC_EXAMPLE, back)

    def test_moving_past_either_end_is_a_noop(self):
        self.assertEqual(SPEC_EXAMPLE, markdown.move_definition(SPEC_EXAMPLE, "water", "left"))
        self.assertEqual(SPEC_EXAMPLE, markdown.move_definition(SPEC_EXAMPLE, "read", "right"))

    def test_refuses_unknown_habit_or_direction(self):
        with self.assertRaises(ValueError):
            markdown.move_definition(SPEC_EXAMPLE, "missing", "right")
        with self.assertRaises(ValueError):
            markdown.move_definition(SPEC_EXAMPLE, "water", "up")


if __name__ == "__main__":
    support.run()
