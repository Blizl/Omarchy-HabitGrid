"""Markdown habit-file parsing and editing for the obsidian-markdown backend.

This module is *backend-internal*: nothing above `bin/habitgrid-obsidian-markdown`
imports it, and the plugin UI never sees a line of markdown. The contract it
implements is docs/SPEC.md in the HabitGrid repo. Two of its rules shape
everything here:

* Lossless round-trip. The file is modelled as its raw lines plus the indices
  of the lines we recognise -- never as structs we throw the text away for and
  re-serialize. Anything we do not understand (notes, frontmatter, extra
  headings) survives verbatim, in place.
* First occurrence wins. Sync conflicts can leave duplicate date sections or
  duplicate habit lines; reads take the first one and writes update the first
  one, leaving the later copies untouched.

Nothing in here touches the filesystem except `read_text` / `write_atomically`,
which keeps the parsing logic trivially unit-testable.
"""

from __future__ import annotations

import os
import re
import tempfile
from dataclasses import dataclass

DEFAULT_HABITS_FILE = "~/Obsidian/2026_Notes_Sync/Habits.md"

DEFINITIONS_HEADING = "Definitions"
LOG_HEADING = "Log"

# `- <name>` or `- <name> | goal: <positive integer>`. The name is everything
# before the optional pipe; SPEC forbids ':' and '|' inside a name because both
# would be ambiguous in a log line.
#
# The trailing `[ \t\r]*` in these patterns is what lets a CRLF file parse: we
# split on LF only, so every line of such a file still carries its CR.
DEFINITION_RE = re.compile(r"^-[ \t]+(?P<body>\S.*?)[ \t\r]*$")
GOAL_RE = re.compile(r"^goal:[ \t]*(?P<goal>\d+)$")

# `- <name>: <non-negative integer>`
ENTRY_RE = re.compile(r"^-[ \t]+(?P<name>[^:|]*[^:|\s])[ \t]*:[ \t]*(?P<count>\d+)[ \t\r]*$")

DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


@dataclass(frozen=True)
class Definition:
    """One habit declared under `## Definitions`."""

    name: str
    goal: int | None  # None when the habit declares no goal
    line_index: int


@dataclass(frozen=True)
class Entry:
    """One `- name: count` line inside a date section."""

    name: str
    count: int
    line_index: int


@dataclass(frozen=True)
class DateSection:
    """One `### YYYY-MM-DD` section: its heading plus the lines that follow."""

    day: str
    heading_index: int
    start: int  # first line after the heading
    end: int  # one past the last line of the section
    entries: tuple[Entry, ...]

    def first_entry(self, name: str) -> Entry | None:
        for entry in self.entries:
            if entry.name == name:
                return entry
        return None


@dataclass(frozen=True)
class HabitFile:
    """A parsed habit file: the raw lines plus what we understood about them."""

    lines: tuple[str, ...]
    ends_with_newline: bool
    definitions: tuple[Definition, ...]
    sections: tuple[DateSection, ...]

    def definition(self, name: str) -> Definition | None:
        for definition in self.definitions:
            if definition.name == name:
                return definition
        return None

    def section(self, day: str) -> DateSection | None:
        """The first section for `day` -- later duplicates are read-only."""
        for section in self.sections:
            if section.day == day:
                return section
        return None

    def count_on(self, day: str, name: str) -> int:
        section = self.section(day)
        if section is None:
            return 0
        entry = section.first_entry(name)
        return entry.count if entry else 0

    def history(self, name: str) -> dict[str, int]:
        """Every logged day for one habit, as {"YYYY-MM-DD": count}.

        Days with no entry are simply absent, and a duplicate date section
        never overwrites the first one.
        """
        counts: dict[str, int] = {}
        for section in self.sections:
            if section.day in counts:
                continue
            entry = section.first_entry(name)
            if entry is not None:
                counts[section.day] = entry.count
        return counts

    def to_text(self) -> str:
        return _join(list(self.lines), self.ends_with_newline)


# --------------------------------------------------------------------------
# Reading and writing
# --------------------------------------------------------------------------


def expand_path(path: str, home: str | None = None) -> str:
    """Absolute path, expanding a leading `~` against $HOME."""
    home = home if home is not None else (os.environ.get("HOME") or os.path.expanduser("~"))
    if path.startswith("~"):
        path = home + path[1:]
    return os.path.abspath(path)


def read_text(path: str) -> str | None:
    """File contents, or None when the file does not exist."""
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    except FileNotFoundError:
        return None


def write_atomically(path: str, text: str) -> None:
    """Replace `path` with `text` in one indivisible step.

    The habit file lives in a Syncthing-synced folder that other devices and
    Obsidian read at any moment, so a reader must never observe a half-written
    file. Writing a temp file in the *same directory* and renaming over the
    original is atomic on POSIX (rename(2) within one filesystem); a
    delete-then-create would expose a window with no file at all, and a temp
    file in /tmp would land on another filesystem where the rename fails.
    """
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, exist_ok=True)

    mode = _existing_file_mode(path)
    handle_fd, temp_path = tempfile.mkstemp(dir=directory, prefix=".habitgrid-", suffix=".tmp")
    try:
        with os.fdopen(handle_fd, "w", encoding="utf-8", newline="") as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        if mode is not None:
            os.chmod(temp_path, mode)
        os.replace(temp_path, path)
    except BaseException:
        # Never leave a stray dotfile behind in the user's vault.
        try:
            os.unlink(temp_path)
        except OSError:
            pass
        raise


def _existing_file_mode(path: str) -> int | None:
    """Permissions of the file we are about to replace, so we keep them."""
    try:
        return os.stat(path).st_mode & 0o7777
    except OSError:
        return None


# --------------------------------------------------------------------------
# Parsing
# --------------------------------------------------------------------------


def parse(text: str) -> HabitFile:
    lines, ends_with_newline = _split_lines(text)
    return HabitFile(
        lines=tuple(lines),
        ends_with_newline=ends_with_newline,
        definitions=tuple(_parse_definitions(lines)),
        sections=tuple(_parse_sections(lines)),
    )


def _split_lines(text: str) -> tuple[list[str], bool]:
    """Split on LF, remembering whether the file ended with one.

    split("\\n") rather than splitlines() so a stray CR stays inside the line
    and is preserved byte-for-byte on lines we do not rewrite.
    """
    if text == "":
        return [], False
    ends_with_newline = text.endswith("\n")
    if ends_with_newline:
        text = text[:-1]
    return text.split("\n"), ends_with_newline


def _heading_level(line: str) -> int:
    """1 for `# x`, 2 for `## x`, 0 for anything that is not a heading."""
    stripped = line.strip()
    if not stripped.startswith("#"):
        return 0
    hashes = len(stripped) - len(stripped.lstrip("#"))
    rest = stripped[hashes:]
    if rest and not rest.startswith(" "):
        return 0  # `#hashtag`, not a heading
    return hashes


def _heading_title(line: str) -> str:
    return line.strip().lstrip("#").strip()


def _find_heading(lines: list[str], title: str, level: int) -> int:
    """Index of the first heading with this level and title, or -1."""
    for index, line in enumerate(lines):
        if _heading_level(line) == level and _heading_title(line) == title:
            return index
    return -1


def _section_end(lines: list[str], start: int, level: int) -> int:
    """Where a section that started at `start` ends: the next heading of the
    same or a shallower level, or the end of the file."""
    for index in range(start, len(lines)):
        found_level = _heading_level(lines[index])
        if 0 < found_level <= level:
            return index
    return len(lines)


def _parse_definitions(lines: list[str]) -> list[Definition]:
    heading_index = _find_heading(lines, DEFINITIONS_HEADING, 2)
    if heading_index < 0:
        return []

    end = _section_end(lines, heading_index + 1, 2)
    definitions: list[Definition] = []
    seen: set[str] = set()
    for index in range(heading_index + 1, end):
        definition = _parse_definition_line(lines[index], index)
        if definition is None or definition.name in seen:
            continue  # unrecognised, or a duplicate the first one already won
        seen.add(definition.name)
        definitions.append(definition)
    return definitions


def _parse_definition_line(line: str, index: int) -> Definition | None:
    match = DEFINITION_RE.match(line)
    if not match:
        return None

    body = match.group("body")
    name_part, pipe, goal_part = body.partition("|")
    name = name_part.strip()
    if not name or ":" in name:
        return None  # SPEC: names may not contain ':' or '|'

    if not pipe:
        return Definition(name=name, goal=None, line_index=index)

    goal_match = GOAL_RE.match(goal_part.strip())
    if not goal_match:
        return None  # malformed goal: preserved and ignored, like a bad count
    goal = int(goal_match.group("goal"))
    if goal <= 0:
        return None  # SPEC requires a positive integer
    return Definition(name=name, goal=goal, line_index=index)


def _parse_sections(lines: list[str]) -> list[DateSection]:
    heading_index = _find_heading(lines, LOG_HEADING, 2)
    if heading_index < 0:
        return []

    log_end = _section_end(lines, heading_index + 1, 2)
    sections: list[DateSection] = []
    for index in range(heading_index + 1, log_end):
        if _heading_level(lines[index]) != 3:
            continue
        day = _heading_title(lines[index])
        if not DATE_RE.match(day):
            continue  # not a date section: its lines stay unrecognised
        start = index + 1
        end = min(_section_end(lines, start, 3), log_end)
        sections.append(
            DateSection(
                day=day,
                heading_index=index,
                start=start,
                end=end,
                entries=tuple(_parse_entries(lines, start, end)),
            )
        )
    return sections


def _parse_entries(lines: list[str], start: int, end: int) -> list[Entry]:
    entries: list[Entry] = []
    seen: set[str] = set()
    for index in range(start, end):
        match = ENTRY_RE.match(lines[index])
        if not match:
            continue  # malformed count or free text: preserved, ignored
        name = match.group("name").strip()
        if not name or name in seen:
            continue
        seen.add(name)
        entries.append(Entry(name=name, count=int(match.group("count")), line_index=index))
    return entries


# --------------------------------------------------------------------------
# Editing
# --------------------------------------------------------------------------


def seed_text(today: str) -> str:
    """The seed template from SPEC.md, for a file that does not exist yet."""
    return (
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
        f"### {today}\n"
    )


def increment(text: str, name: str, day: str) -> str:
    """Return `text` with habit `name` on `day` counted one higher.

    Follows SPEC's writing rules: find today's section (inserting it below
    `## Log`, newest-first, when missing), then bump the *first* matching
    habit line (appending one when missing). Every other byte is untouched.
    """
    parsed = parse(text)
    lines = list(parsed.lines)
    ends_with_newline = parsed.ends_with_newline

    section = parsed.section(day)
    if section is None:
        lines, ends_with_newline = _insert_date_section(lines, ends_with_newline, day)
        # Re-parse so the new section's line indices are the real ones.
        parsed = parse(_join(lines, ends_with_newline))
        lines = list(parsed.lines)
        section = parsed.section(day)
        assert section is not None  # we just inserted it

    entry = section.first_entry(name)
    if entry is None:
        lines = _append_entry(lines, section, name, 1)
    else:
        lines[entry.line_index] = _entry_line(name, entry.count + 1, lines[entry.line_index])

    return _join(lines, ends_with_newline)


def decrement(text: str, name: str, day: str) -> str:
    """Return `text` with habit `name` on `day` counted one lower, floored at 0.

    Unlike `increment` this never creates anything. Undoing a mis-click should
    not invent a `- habit: 0` line for a day the user never logged, nor a date
    section for a day with no entries at all.
    """
    parsed = parse(text)
    section = parsed.section(day)
    if section is None:
        return text

    entry = section.first_entry(name)
    if entry is None:
        return text

    lines = list(parsed.lines)
    lines[entry.line_index] = _entry_line(
        name, max(0, entry.count - 1), lines[entry.line_index]
    )
    return _join(lines, parsed.ends_with_newline)


def _join(lines: list[str], ends_with_newline: bool) -> str:
    text = "\n".join(lines)
    if ends_with_newline:
        text += "\n"
    return text


def _entry_line(name: str, count: int, previous_line: str = "") -> str:
    """`- name: count`, keeping a CR if the file uses CRLF endings."""
    carriage_return = "\r" if previous_line.endswith("\r") else ""
    return f"- {name}: {count}{carriage_return}"


def _insert_date_section(
    lines: list[str], ends_with_newline: bool, day: str
) -> tuple[list[str], bool]:
    """Insert `### day` directly below `## Log`, keeping the log newest-first."""
    lines = list(lines)
    log_index = _find_heading(lines, LOG_HEADING, 2)
    if log_index < 0:
        lines, ends_with_newline = _append_log_heading(lines)
        log_index = _find_heading(lines, LOG_HEADING, 2)

    insert_at = log_index + 1
    block = ["", f"### {day}", ""]
    if insert_at < len(lines) and lines[insert_at].strip() == "":
        block.pop()  # a blank line is already there; it is our separator
    if insert_at >= len(lines):
        block.pop()  # nothing follows, so no trailing blank is needed
        ends_with_newline = True

    lines[insert_at:insert_at] = block
    return lines, ends_with_newline


def _append_log_heading(lines: list[str]) -> tuple[list[str], bool]:
    """Add `## Log` at the end of a file that has no log section yet."""
    lines = list(lines)
    if lines and lines[-1].strip() != "":
        lines.append("")
    lines.append(f"## {LOG_HEADING}")
    # A file we just appended a heading to always ends with a newline.
    return lines, True


def _append_entry(lines: list[str], section: DateSection, name: str, count: int) -> list[str]:
    """Add `- name: count` at the end of an existing date section."""
    lines = list(lines)

    last_content = None
    for index in range(section.start, section.end):
        if lines[index].strip():
            last_content = index

    if last_content is not None:
        insert_at = last_content + 1
        block = [_entry_line(name, count)]
    elif section.start < section.end and lines[section.start].strip() == "":
        # Empty section that already has the canonical blank line under its
        # heading: put the bullet after that blank line.
        insert_at = section.start + 1
        block = [_entry_line(name, count)]
    else:
        insert_at = section.start
        block = ["", _entry_line(name, count)]

    lines[insert_at:insert_at] = block

    # Sections are separated by a blank line. Appending into a section that was
    # only a blank line (a date section we just inserted) would otherwise leave
    # the bullet touching the next `###` heading.
    after_block = insert_at + len(block)
    if after_block < len(lines) and _heading_level(lines[after_block]) > 0:
        lines.insert(after_block, "")

    return lines
