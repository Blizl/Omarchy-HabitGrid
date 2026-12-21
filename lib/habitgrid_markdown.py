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

import contextlib
import errno
import fcntl
import hashlib
import os
import re
import tempfile
from collections.abc import Callable
from dataclasses import dataclass

DEFAULT_HABITS_FILE = "~/Obsidian/2026_Notes_Sync/Habits.md"

DEFINITIONS_HEADING = "Definitions"
LOG_HEADING = "Log"

# SPEC's only normative restriction on a habit name: ':' and '|' would both be
# ambiguous in a log line, so a name may not contain either. Everything else,
# including non-ASCII, is a valid name.
FORBIDDEN_NAME_CHARACTERS = (":", "|")

# `- <name>` or `- <name> | goal: <positive integer>`. The name is everything
# before the optional pipe; SPEC forbids ':' and '|' inside a name because both
# would be ambiguous in a log line.
#
# The trailing `[ \t\r]*` in these patterns is what lets a CRLF file parse: we
# split on LF only, so every line of such a file still carries its CR.
DEFINITION_RE = re.compile(r"^-[ \t]+(?P<body>\S.*?)[ \t\r]*$")
GOAL_RE = re.compile(r"^goal:[ \t]*(?P<goal>\d+)$")

# What a goal typed by a human may look like before we believe it. ASCII only:
# `int()` accepts several Unicode digit families and we would rather refuse an
# ambiguous "8" than write one nobody can read back.
DIGITS_RE = re.compile(r"[0-9]+")

GOAL_MESSAGE = "goal must be a positive whole number, like 8"
ZERO_GOAL_MESSAGE = "a goal of 0 is the same as no goal -- leave it out"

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

    def definition_like(self, name: str) -> Definition | None:
        """The first definition whose name differs from `name` only in case.

        Reading is exact and stays exact: `Water` and `water` are two habits to
        this parser, because they are two habits to SPEC and to every log line
        already written. This is for *creating* one, where the same two strings
        almost never mean two intentions -- see `add_definition`.
        """
        folded = name.casefold()
        for definition in self.definitions:
            if definition.name.casefold() == folded:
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


class ConcurrentModificationError(OSError):
    """The target habit file changed or appeared while an edit was in flight."""


@dataclass(frozen=True)
class FileSnapshot:
    """Identity and content digest of a habit file at the moment it was read."""

    text: str | None
    dev: int | None = None
    ino: int | None = None
    size: int | None = None
    mtime_ns: int | None = None
    sha256: str | None = None
    mode: int | None = None

    def matches(self, other: FileSnapshot) -> bool:
        return (
            self.text is not None
            and other.text is not None
            and self.dev == other.dev
            and self.ino == other.ino
            and self.size == other.size
            and self.mtime_ns == other.mtime_ns
            and self.sha256 == other.sha256
        )


def read_snapshot(path: str) -> FileSnapshot:
    """Read `path` together with its inode identity, size, mtime and SHA-256."""
    try:
        with open(path, "rb") as handle:
            stat = os.fstat(handle.fileno())
            raw = handle.read()
    except FileNotFoundError:
        return FileSnapshot(text=None)

    return FileSnapshot(
        text=raw.decode("utf-8"),
        dev=stat.st_dev,
        ino=stat.st_ino,
        size=stat.st_size,
        mtime_ns=stat.st_mtime_ns,
        sha256=hashlib.sha256(raw).hexdigest(),
        mode=stat.st_mode & 0o7777,
    )


def read_text(path: str) -> str | None:
    """File contents, or None when the file does not exist."""
    return read_snapshot(path).text


def _lock_path(path: str) -> str:
    """Advisory lock path in the user cache dir so the vault stays clean."""
    cache_home = os.environ.get("XDG_CACHE_HOME") or os.path.join(
        os.environ.get("HOME") or os.path.expanduser("~"), ".cache"
    )
    canonical = os.path.realpath(path)
    digest = hashlib.sha256(canonical.encode("utf-8")).hexdigest()
    return os.path.join(cache_home, "habitgrid", "locks", f"{digest}.lock")


@contextlib.contextmanager
def file_lock(path: str):
    """Serialize HabitGrid writers targeting the same canonical habit file."""
    lock_file = _lock_path(path)
    os.makedirs(os.path.dirname(lock_file), mode=0o700, exist_ok=True)
    fd = os.open(lock_file, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def _create_exclusively(path: str, text: str, temp_path: str) -> None:
    """Publish `temp_path` to `path` only if `path` does not exist yet.

    Uses `os.link` first so creation is both atomic (readers never see a
    partial write) and exclusive (`EEXIST` if the file appeared concurrently).
    Falls back to `O_CREAT | O_EXCL` on filesystems that disallow hard links.
    """
    try:
        os.link(temp_path, path)
    except FileExistsError as error:
        raise ConcurrentModificationError(
            f"habit file appeared concurrently: {path}"
        ) from error
    except OSError as error:
        if error.errno not in (errno.EPERM, errno.EOPNOTSUPP, errno.EXDEV, errno.ENOTSUP):
            raise
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError as exists_error:
            raise ConcurrentModificationError(
                f"habit file appeared concurrently: {path}"
            ) from exists_error
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
    os.unlink(temp_path)


def write_atomically(path: str, text: str, expected: FileSnapshot | None = None) -> None:
    """Replace `path` with `text` in one indivisible step.

    The habit file lives in a Syncthing-synced folder that other devices and
    Obsidian read at any moment, so a reader must never observe a half-written
    file. Writing a temp file in the *same directory* and renaming over the
    original is atomic on POSIX (rename(2) within one filesystem); a
    delete-then-create would expose a window with no file at all, and a temp
    file in /tmp would land on another filesystem where the rename fails.

    When `expected` is provided:
    - If `expected.text is None`, `path` is created exclusively and never
      overwrites a file that appeared concurrently.
    - Otherwise, `path`'s inode identity, size, mtime and SHA-256 digest are
      revalidated immediately before `os.replace`, raising
      `ConcurrentModificationError` if an external edit occurred.
    """
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, exist_ok=True)

    mode = (
        expected.mode
        if expected is not None and expected.mode is not None
        else _existing_file_mode(path)
    )
    handle_fd, temp_path = tempfile.mkstemp(dir=directory, prefix=".habitgrid-", suffix=".tmp")
    try:
        with os.fdopen(handle_fd, "w", encoding="utf-8", newline="") as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())

        if expected is not None and expected.text is None:
            _create_exclusively(path, text, temp_path)
            return

        if mode is not None:
            os.chmod(temp_path, mode)

        if expected is not None:
            current = read_snapshot(path)
            if not expected.matches(current):
                raise ConcurrentModificationError(
                    f"habit file changed concurrently: {path}"
                )

        os.replace(temp_path, path)
    except BaseException:
        # Never leave a stray dotfile behind in the user's vault.
        try:
            os.unlink(temp_path)
        except OSError:
            pass
        raise


def ensure_seeded(path: str, today: str) -> str:
    """Return `path`'s text, exclusively creating SPEC's seed file if absent."""
    snap = read_snapshot(path)
    if snap.text is not None:
        return snap.text

    with file_lock(path):
        snap = read_snapshot(path)
        if snap.text is not None:
            return snap.text

        seeded = seed_text(today)
        try:
            write_atomically(path, seeded, expected=snap)
            return seeded
        except ConcurrentModificationError:
            current = read_snapshot(path)
            if current.text is not None:
                return current.text
            raise


def mutate_file(
    path: str,
    today: str,
    transform: Callable[[str], str],
    *,
    max_retries: int = 3,
) -> str:
    """Run a serialized, conflict-checked read-modify-write against `path`.

    HabitGrid writers are serialized via `file_lock`. Before replacing `path`,
    its identity and contents are revalidated; if an external editor or sync
    changed the file in the meantime, the file is reloaded and `transform` is
    reapplied up to `max_retries` times before raising
    `ConcurrentModificationError`.
    """
    with file_lock(path):
        for _ in range(max(1, max_retries)):
            snap = read_snapshot(path)
            base_text = seed_text(today) if snap.text is None else snap.text
            updated = transform(base_text)
            if snap.text is not None and updated == snap.text:
                return updated
            try:
                write_atomically(path, updated, expected=snap)
                return updated
            except ConcurrentModificationError:
                continue

        raise ConcurrentModificationError(
            f"conflict: {path} was modified concurrently; retry the change"
        )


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


def validate_name(name: str) -> str:
    """The habit name as it will be written, or ValueError saying why it cannot.

    The rule is SPEC's and nothing more: a name is what the user typed with the
    surrounding whitespace trimmed, it may not be empty, and it may not contain
    ':' or '|'. Case is *not* folded -- `Water` is stored as `Water`, and the
    parser will only ever match it as `Water`. Whether a file should hold both
    spellings at once is `add_definition`'s judgement, not this one's.
    """
    cleaned = name.strip()
    if not cleaned:
        raise ValueError("habit name must not be empty")
    if any(character in cleaned for character in FORBIDDEN_NAME_CHARACTERS):
        raise ValueError("habit names must not contain ':' or '|'")
    if "\n" in cleaned or "\r" in cleaned:
        # A definition is one bullet on one line; a second line would silently
        # become unrecognised text sitting under `## Definitions`.
        raise ValueError("habit names must be a single line")
    return cleaned


def validate_goal(raw, clearable: bool = False) -> int | None:
    """The goal as it will be written, or None for a habit without one.

    Accepts whatever a caller plausibly holds: None for "no goal", an int, or
    the digits a user typed into a field. SPEC's grammar is
    `| goal: <positive integer>` and nothing else, so a goal we cannot write
    that way is refused here -- writing it anyway would produce a line the
    parser then quietly ignores, and a habit that silently loses its goal is
    worse than one that refuses to be created.

    `clearable` is what tells the two callers apart, and only 0 and an empty
    field can tell. Naming a *new* habit, "0 times a day" is a mistake with an
    obvious fix, so it is refused by pointing at the fix: leave the goal out.
    Editing an existing one, that same 0 is the fix -- "no goal" is a state the
    habit can now be moved into, and clearing the field is how anyone would
    expect to say so -- so it returns None and `set_goal` drops the ` | goal: N`
    off the line. Everything else about a goal is the same rule either way.
    """
    if raw is None:
        return None
    # bool is an int in Python, and `True` is not a goal of 1.
    if isinstance(raw, bool):
        raise ValueError(GOAL_MESSAGE)
    if isinstance(raw, int):
        value = raw
    else:
        text = str(raw).strip()
        if clearable and text == "":
            return None  # a field the user emptied is a goal they took off
        if not DIGITS_RE.fullmatch(text):
            raise ValueError(GOAL_MESSAGE)
        value = int(text)
    if value == 0:
        if clearable:
            return None
        raise ValueError(ZERO_GOAL_MESSAGE)
    if value < 0:
        raise ValueError(GOAL_MESSAGE)
    return value


def add_definition(text: str, name: str, goal=None) -> str:
    """Return `text` with `- name` added under the first `## Definitions`.

    With a goal it writes SPEC's `- name | goal: N` instead, which is the only
    way a habit ever gets one: "8 times a day" is the habit, not a setting
    attached to it afterwards.

    The new habit lands *after* the last bullet of that section, because
    definition order is what the chip row and every other picker show: adding
    one must not renumber the habits already there.

    A file with no `## Definitions` heading gets one -- above `## Log` when
    there is a log, so the file keeps SPEC's canonical order, and at the end
    otherwise. Raises ValueError for a name SPEC forbids, a goal SPEC forbids,
    and a habit that is already defined; the caller has better words for the
    user than a file quietly gaining a second `- water`.

    "Already defined" is the one judgement here that ignores case. Everything
    that *reads* this file matches names exactly -- it has to, since every log
    line was written against an exact name -- but somebody typing `Water` at a
    file that already has `water` has not decided to track two things, they
    have mistyped one, and two chips a letter apart is a worse outcome than a
    refusal. The message names the spelling that already exists, so the fix is
    obvious. The phone app refuses the same way, and a habit that means to be
    a second habit can still be `Water intake`.
    """
    cleaned = validate_name(name)
    # Before parse(), let alone before any write: a refused goal must leave the
    # file exactly as it was, like a refused name does.
    target = validate_goal(goal)
    parsed = parse(text)
    existing = parsed.definition_like(cleaned)
    if existing is not None:
        raise ValueError(f"habit '{existing.name}' is already defined")

    lines = list(parsed.lines)
    ends_with_newline = parsed.ends_with_newline

    heading_index = _find_heading(lines, DEFINITIONS_HEADING, 2)
    if heading_index < 0:
        lines, ends_with_newline, heading_index = _insert_definitions_heading(
            lines, ends_with_newline
        )

    return _join(_append_definition(lines, heading_index, cleaned, target), ends_with_newline)


def remove_definition(text: str, name: str) -> str:
    """Return `text` with `- name` dropped from the first `## Definitions`.

    Definition-only, deliberately: every log line stays exactly where it is, so
    the habit's whole grid comes back if it is ever defined again. "I am not
    tracking this any more" and "this never happened" are different requests,
    and only the first is one a panel should be able to answer.

    Exactly one line goes -- the *first* definition of that name, matching the
    first-occurrence rule reads follow -- plus at most one blank line that
    would otherwise have doubled up where the bullet stood. A habit that is not
    defined raises ValueError rather than silently doing nothing, because the
    caller has just been told to delete something.
    """
    cleaned = validate_name(name)
    parsed = parse(text)
    definition = parsed.definition(cleaned)
    if definition is None:
        raise ValueError(f"habit '{cleaned}' is not defined")

    lines = list(parsed.lines)
    index = definition.line_index
    del lines[index]

    # Taking a line out must not leave two blank lines where there was one: a
    # bullet `add_definition` slipped between two blanks has to be able to
    # leave again without thickening the gap it sat in.
    if 0 < index < len(lines) and lines[index - 1].strip() == "" and lines[index].strip() == "":
        del lines[index]

    return _join(lines, parsed.ends_with_newline)


def set_goal(text: str, name: str, goal) -> str:
    """Return `text` with habit `name`'s goal changed, added, or taken away.

    Only the goal moves. The name keeps the exact spelling, spacing and casing
    it already has in the file -- `-   Morning  Café  | goal: 3` comes back as
    `-   Morning  Café | goal: 5`, not as a canonically rewritten bullet --
    because that line is the user's, and every log line ever written matches
    that spelling. This is the difference between editing a habit's goal and
    deleting the habit to add it back with a different one.

    A goal of 0, or an empty one, clears it: the ` | goal: N` comes off and the
    habit stays exactly where it is in the list, tracked, and levelled against
    its own typical day instead of a target. Adding a goal to a habit that has
    none appends SPEC's canonical ` | goal: N`, since there is no previous
    spelling of it to preserve.

    Raises ValueError for a name SPEC forbids, a goal SPEC forbids, and a habit
    that is not defined -- the caller has been told to change something, and
    silently changing nothing is the one answer that cannot be acted on.
    """
    cleaned = validate_name(name)
    # Before parse(), like `add_definition`: a refused goal leaves the file
    # exactly as it was rather than half-edited.
    target = validate_goal(goal, clearable=True)
    parsed = parse(text)
    definition = parsed.definition(cleaned)
    if definition is None:
        raise ValueError(f"habit '{cleaned}' is not defined")

    lines = list(parsed.lines)
    lines[definition.line_index] = _with_goal(lines[definition.line_index], target)
    return _join(lines, parsed.ends_with_newline)


def rename_definition(text: str, old: str, new: str) -> str:
    """Return `text` with habit `old` called `new` -- log lines and all.

    This is the one write that spans both sections, and that is the whole
    point of it: the definition line is rewritten *and* every log entry that
    carries the old spelling, so the habit keeps every count it ever earned.
    A writer that edited the definition and left the log alone would deliver
    archive-plus-create wearing rename's name -- the history would go dark the
    moment the definition stopped matching it -- and it would strand the old
    name's entries where a habit created under that name later would silently
    adopt them.

    Only the name's bytes move. The bullet, the indentation, the spacing that
    leads into a `|`, the goal suffix, the count and a CR are all copied
    through, exactly as `set_goal` copies the name through: this is an edit of
    the user's line, not a canonical rebuild of it.

    Raises ValueError for a name SPEC forbids, a habit that is not defined,
    and a `new` that another definition already owns -- naming the spelling
    that exists, like `add_definition`, so the fix is obvious. A rename onto a
    name that differs only in case is *not* a collision when it is the same
    habit: `Water` -> `water` is exactly the capitalisation repair the check
    most often stands in the way of, and a habit always matches itself.

    A second definition bearing `old`'s own name refuses the rename, where
    `set_goal` and `remove_definition` would carry on past it. They touch one
    line, so a sync-conflict duplicate stays a shadowed duplicate; renaming
    around one splits the habit in two -- the edited copy walks off with the
    whole history and the untouched copy is promoted to a defined habit with
    nothing under it, and no reader of the result could tell they were ever
    one thing.
    """
    cleaned_old = validate_name(old)
    # Before parse(), like `add_definition`: a refused name leaves the file
    # exactly as it was rather than half-renamed, and a half-applied rename is
    # the worst outcome this module has -- it splits one habit into two that
    # no client can rejoin.
    cleaned_new = validate_name(new)
    parsed = parse(text)
    lines = list(parsed.lines)

    definition = parsed.definition(cleaned_old)
    if definition is None:
        raise ValueError(f"habit '{cleaned_old}' is not defined")
    # An editor prefilled with the name already in the file and submitted
    # unchanged is how people look at things, not how they edit them: nothing
    # to write, and not an error either (SPEC's set-goal rule 7).
    if cleaned_new == cleaned_old:
        return text
    if len(_definitions_named(lines, cleaned_old)) > 1:
        # Renaming around a sync conflict's copy would hand the history to one
        # line and promote the other to an empty habit -- name the duplication
        # itself, not a collision the user's new name never caused.
        raise ValueError(
            f"habit '{cleaned_old}' is defined more than once"
            " -- remove the duplicate line first"
        )

    for other in parsed.definitions:
        if other.line_index == definition.line_index:
            continue  # a habit always collides with itself; that is not a collision
        if other.name.casefold() == cleaned_new.casefold():
            # Exact is the format rule -- rewriting one habit's log lines to a
            # name another owns merges two histories -- and case-insensitive is
            # creation's own validation, reused with creation's message.
            raise ValueError(f"habit '{other.name}' is already defined")

    lines[definition.line_index] = _with_name(lines[definition.line_index], cleaned_new)
    for index in _log_entry_indices(lines, cleaned_old):
        lines[index] = _renamed_entry(lines[index], cleaned_new)
    return _join(lines, parsed.ends_with_newline)


def move_definition(text: str, name: str, direction: str) -> str:
    """Swap `name`'s definition bullet with its left or right neighbour.

    Only the two definition lines trade places, byte for byte, so indentation,
    goals, prose and log entries stay untouched. Moving past either end of the
    definition list is a no-op that returns `text` unchanged.
    """
    cleaned = validate_name(name)
    if direction not in ("left", "right"):
        raise ValueError("direction must be 'left' or 'right'")

    parsed = parse(text)
    index = next(
        (i for i, definition in enumerate(parsed.definitions) if definition.name == cleaned),
        -1,
    )
    if index < 0:
        raise ValueError(f"habit '{cleaned}' is not defined")

    target = index - 1 if direction == "left" else index + 1
    if target < 0 or target >= len(parsed.definitions):
        return text

    lines = list(parsed.lines)
    src_line = parsed.definitions[index].line_index
    dst_line = parsed.definitions[target].line_index
    lines[src_line], lines[dst_line] = lines[dst_line], lines[src_line]
    return _join(lines, parsed.ends_with_newline)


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


def _definition_line(name: str, previous_line: str = "", goal: int | None = None) -> str:
    """`- name`, or `- name | goal: N`, keeping a CR on a CRLF file."""
    carriage_return = "\r" if previous_line.endswith("\r") else ""
    target = f" | goal: {goal}" if goal else ""
    return f"- {name}{target}{carriage_return}"


def _with_goal(line: str, goal: int | None) -> str:
    """One definition line with its goal replaced, added, or removed.

    Everything that is not the goal is copied through byte for byte: the bullet
    and the indentation in front of the name, the name itself, and whatever
    trailing whitespace or CR the line ends with. Only the part a `|`
    introduces is ours -- the user never wrote it in their own hand, we did.

    The caller has already established that this line parsed as a definition,
    so the match cannot fail.
    """
    match = DEFINITION_RE.match(line)
    assert match is not None  # the parser found a Definition here
    body = match.group("body")
    prefix = line[: match.start("body")]  # "- ", with its exact spacing
    suffix = line[match.end("body"):]  # trailing spaces and a CR, if any

    # `body` already ends at its last non-space character, so a goal-less line
    # is its own name; a line with a goal keeps the name up to the pipe.
    name_part, pipe, _ = body.partition("|")
    kept = name_part.rstrip(" \t") if pipe else body

    target = f" | goal: {goal}" if goal else ""
    return f"{prefix}{kept}{target}{suffix}"


def _with_name(line: str, name: str) -> str:
    """One definition line under a new name, byte for byte otherwise.

    The mirror of `_with_goal`: there the goal was ours and the name the
    user's, here it is the other way round. The bullet and the indentation in
    front of the name, the spacing that leads into a `|`, the goal suffix in
    whatever spelling it already has, and any trailing whitespace or CR are
    all copied through -- `-   Morning  Café  | goal: 3` renamed comes back as
    `-   Evening Café  | goal: 3`, not as a canonically rebuilt bullet.

    The caller has already established that this line parsed as a definition,
    so the match cannot fail.
    """
    match = DEFINITION_RE.match(line)
    assert match is not None  # the parser found a Definition here
    body = match.group("body")
    prefix = line[: match.start("body")]  # "- ", with its exact spacing
    suffix = line[match.end("body"):]  # trailing spaces and a CR, if any

    # `body` already ends at its last non-space character, so a goal-less line
    # is its own name; a line with a goal keeps the name up to the pipe.
    name_part, pipe, _ = body.partition("|")
    kept = name_part.rstrip(" \t") if pipe else body
    return f"{prefix}{name}{body[len(kept):]}{suffix}"


def _renamed_entry(line: str, name: str) -> str:
    """One log line under a new name, byte for byte otherwise.

    Not `_entry_line`, which writes a canonical bullet: the count, the spacing
    around the `:` and the line's ending are the user's or another client's,
    and a rename has no business tidying them on its way past.
    """
    match = ENTRY_RE.match(line)
    assert match is not None  # the caller matched it to find this line
    return line[: match.start("name")] + name + line[match.end("name"):]


def _definitions_named(lines: list[str], name: str) -> list[int]:
    """Every definition line in the first section bearing exactly `name`.

    `parse()` cannot answer this: reading is first-occurrence-wins, so it
    hands back one Definition per name and a sync conflict's exact duplicate
    is already invisible by then. Rename is the one write that has to see it.
    """
    heading_index = _find_heading(lines, DEFINITIONS_HEADING, 2)
    if heading_index < 0:
        return []

    end = _section_end(lines, heading_index + 1, 2)
    found = []
    for index in range(heading_index + 1, end):
        definition = _parse_definition_line(lines[index], index)
        if definition is not None and definition.name == name:
            found.append(index)
    return found


def _log_entry_indices(lines: list[str], name: str) -> list[int]:
    """Every log line the parser reads as `name`'s count, anywhere in the file.

    Deliberately not `parsed.sections`, which stops at the first `## Log` and
    hands back the first entry per day: those are *reading* disciplines, and
    they survive this rewrite untouched, since preserving the order and the
    count of every line means whichever duplicate won a day's read before the
    rename wins it after. Rename has the opposite duty -- after it no log line
    may still carry the old name, or a habit created under that name later
    would inherit somebody else's leftovers -- so this walks every date
    section under every `## Log` heading, duplicates included.

    A line the parser does not recognise (`- water: lots`) is an unknown line
    and is not returned: it was never this habit's history, and the lossless
    round-trip owns it.
    """
    found = []
    in_log = False
    in_day = False
    for index, line in enumerate(lines):
        level = _heading_level(line)
        if 0 < level <= 2:
            in_log = level == 2 and _heading_title(line) == LOG_HEADING
            in_day = False
            continue
        if level == 3:
            # Level 4 and deeper do not end a date section, exactly as
            # `_section_end` has it, so they are left to fall through.
            in_day = in_log and bool(DATE_RE.match(_heading_title(line)))
            continue
        if not in_day:
            continue
        match = ENTRY_RE.match(line)
        if match and match.group("name").strip() == name:
            found.append(index)
    return found


def _insert_definitions_heading(
    lines: list[str], ends_with_newline: bool
) -> tuple[list[str], bool, int]:
    """Give a file with no `## Definitions` one. Returns the heading's index.

    SPEC's canonical order is Definitions before Log, so a file that already
    has a log gets the heading directly above it rather than at the end, where
    the definitions would read as belonging to the last date section.
    """
    lines = list(lines)
    log_index = _find_heading(lines, LOG_HEADING, 2)

    if log_index < 0:
        if lines and lines[-1].strip() != "":
            lines.append("")
        lines.append(f"## {DEFINITIONS_HEADING}")
        # A file we just appended a heading to always ends with a newline.
        return lines, True, len(lines) - 1

    block = [f"## {DEFINITIONS_HEADING}", ""]
    if log_index > 0 and lines[log_index - 1].strip() != "":
        block.insert(0, "")  # headings are separated by a blank line
    lines[log_index:log_index] = block
    return lines, ends_with_newline, log_index + (1 if block[0] == "" else 0)


def _append_definition(lines: list[str], heading_index: int, name: str,
                       goal: int | None = None) -> list[str]:
    """Add `- name` after the last bullet of the definitions section."""
    lines = list(lines)
    end = _section_end(lines, heading_index + 1, 2)

    # The last bullet, not the last line: a note the user left under the list
    # should stay under the list, and a new habit belongs with the others.
    last_bullet = None
    for index in range(heading_index + 1, end):
        if DEFINITION_RE.match(lines[index]):
            last_bullet = index

    if last_bullet is not None:
        insert_at = last_bullet + 1
        block = [_definition_line(name, lines[last_bullet], goal)]
    elif heading_index + 1 < end and lines[heading_index + 1].strip() == "":
        # A section with no habits yet, already carrying the canonical blank
        # line under its heading: the bullet goes after that blank line.
        insert_at = heading_index + 2
        block = [_definition_line(name, "", goal)]
    else:
        insert_at = heading_index + 1
        block = ["", _definition_line(name, "", goal)]

    lines[insert_at:insert_at] = block

    # Sections are separated by a blank line, so a bullet must never end up
    # touching the heading of whatever comes next.
    after_block = insert_at + len(block)
    if after_block < len(lines) and _heading_level(lines[after_block]) > 0:
        lines.insert(after_block, "")

    return lines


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
