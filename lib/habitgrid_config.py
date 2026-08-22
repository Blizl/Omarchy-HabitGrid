"""Reading ~/.config/habitgrid/config.json and resolving the backends to run.

Every field is optional. A missing, empty or broken config file leaves the
plugin fully working on defaults -- a desktop widget that refuses to draw
because of a typo in a config file is worse than one that draws with defaults
and says so, which is why problems come back as `warnings` instead of raising.

A config names one or more **sources**, each a backend plus its options:

    {"sources": [{"backend": "obsidian-markdown", "file": "~/Habits.md"},
                 {"backend": "github-contributions", "username": "octocat"}]}

The older single-backend shape still works and means a one-source list:

    {"backend": "obsidian-markdown",
     "backends": {"obsidian-markdown": {"file": "~/Habits.md"}}}
"""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass, field

CONFIG_RELATIVE_PATH = "habitgrid/config.json"

DEFAULT_BACKEND = "obsidian-markdown"
DEFAULT_PULL_INTERVAL_SECONDS = 30
DEFAULT_PUSH_MODE = "immediate"
SUPPORTED_PUSH_MODES = ("immediate",)

# "github" keeps the fixed contribution greens; "theme" derives the ramp from
# the Omarchy accent. Two values on purpose -- see design/DESIGN.md §14.4.
DEFAULT_PALETTE = "github"
SUPPORTED_PALETTES = ("github", "theme")

# How much history the front-end asks backends for. 53 weeks is SPEC's default
# heatmap window, and it is also what bounds the streak we can compute.
HISTORY_DAYS = 371

# Backend option keys have to survive being turned into environment variable
# names, so they are limited to what an identifier can hold.
OPTION_KEY_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_-]*$")

ENV_PREFIX = "HABITGRID_OPT_"

# Past four sources the chip row's group dividers stop communicating, so a
# longer list is a config error rather than a silent truncation (DESIGN §15.7).
MAX_SOURCES = 4

# Habits you can log come first: the eye and the default selection land left.
WRITABLE_BACKEND = "obsidian-markdown"


@dataclass(frozen=True)
class Source:
    """One backend the panel reads from, with the options it was given."""

    backend: str
    options: dict = field(default_factory=dict)
    index: int = 0

    def to_dict(self) -> dict:
        return {"index": self.index, "backend": self.backend, "options": self.options}


@dataclass(frozen=True)
class Config:
    """The effective configuration: what the file said, plus defaults."""

    path: str
    exists: bool
    sources: tuple[Source, ...]
    pull_interval_seconds: int = DEFAULT_PULL_INTERVAL_SECONDS
    push_mode: str = DEFAULT_PUSH_MODE
    palette: str = DEFAULT_PALETTE
    warnings: tuple[str, ...] = ()

    @property
    def too_many_sources(self) -> bool:
        return len(self.sources) > MAX_SOURCES

    @property
    def display_sources(self) -> tuple[Source, ...]:
        """Sources in chip order: the ones you can log to first."""
        writable = [s for s in self.sources if s.backend == WRITABLE_BACKEND]
        others = [s for s in self.sources if s.backend != WRITABLE_BACKEND]
        return tuple(writable + others)

    @property
    def backend(self) -> str:
        """The first source's backend, for single-source callers."""
        return self.sources[0].backend if self.sources else DEFAULT_BACKEND

    @property
    def options(self) -> dict:
        return self.sources[0].options if self.sources else {}

    def to_dict(self) -> dict:
        return {
            "path": self.path,
            "exists": self.exists,
            "backend": self.backend,
            "options": self.options,
            "sources": [source.to_dict() for source in self.sources],
            "palette": self.palette,
            "sync": {
                "pullIntervalSeconds": self.pull_interval_seconds,
                "pushMode": self.push_mode,
            },
            "warnings": list(self.warnings),
        }


def config_path(env: dict[str, str] | None = None) -> str:
    """Absolute path of the config file, honouring XDG_CONFIG_HOME."""
    env = os.environ if env is None else env
    config_home = env.get("XDG_CONFIG_HOME") or os.path.join(home_dir(env), ".config")
    return os.path.join(config_home, CONFIG_RELATIVE_PATH)


def home_dir(env: dict[str, str] | None = None) -> str:
    env = os.environ if env is None else env
    return env.get("HOME") or os.path.expanduser("~")


def load(path: str | None = None, env: dict[str, str] | None = None) -> Config:
    """Read the config file, filling in defaults for everything absent."""
    env = os.environ if env is None else env
    path = path or config_path(env)

    raw_text = _read(path)
    if raw_text is None:
        return Config(path=path, exists=False, sources=(_default_source(),))

    warnings: list[str] = []
    document = _parse_json_object(raw_text, warnings)

    return Config(
        path=path,
        exists=True,
        sources=_read_sources(document, warnings),
        pull_interval_seconds=_read_pull_interval(document, warnings),
        push_mode=_read_push_mode(document, warnings),
        palette=_read_palette(document, warnings),
        warnings=tuple(warnings),
    )


def _default_source() -> Source:
    return Source(backend=DEFAULT_BACKEND, options={}, index=0)


def _read(path: str) -> str | None:
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    except (FileNotFoundError, IsADirectoryError):
        return None
    except (OSError, UnicodeDecodeError):
        return None


def _parse_json_object(raw_text: str, warnings: list[str]) -> dict:
    if raw_text.strip() == "":
        return {}
    try:
        document = json.loads(raw_text)
    except json.JSONDecodeError as error:
        warnings.append(
            f"config is not valid JSON ({error.msg} on line {error.lineno}); using defaults"
        )
        return {}
    if not isinstance(document, dict):
        warnings.append("config must be a JSON object; using defaults")
        return {}
    return document


# --------------------------------------------------------------------------
# Sources
# --------------------------------------------------------------------------


def _read_sources(document: dict, warnings: list[str]) -> tuple[Source, ...]:
    if "sources" in document:
        sources = _read_sources_array(document.get("sources"), warnings)
        if sources:
            return sources
        # A broken sources array still leaves a working plugin.
        return (_default_source(),)
    return (_read_legacy_source(document, warnings),)


def _read_sources_array(raw, warnings: list[str]) -> tuple[Source, ...]:
    if not isinstance(raw, list):
        warnings.append('"sources" must be a JSON array; using the default backend')
        return ()

    sources: list[Source] = []
    for entry in raw:
        if not isinstance(entry, dict):
            warnings.append("each source must be a JSON object; skipping one")
            continue
        backend = entry.get("backend")
        if not isinstance(backend, str) or backend.strip() == "":
            warnings.append('each source needs a non-empty "backend"; skipping one')
            continue
        options = {key: value for key, value in entry.items() if key != "backend"}
        sources.append(Source(backend=backend.strip(), options=options, index=len(sources)))

    if not sources:
        warnings.append('"sources" contained no usable entry; using the default backend')
    return tuple(sources)


def _read_legacy_source(document: dict, warnings: list[str]) -> Source:
    """The single-backend shape: `backend` plus a `backends` lookup table."""
    backend = document.get("backend", DEFAULT_BACKEND)
    if not isinstance(backend, str) or backend.strip() == "":
        warnings.append(f'"backend" must be a non-empty string; using "{DEFAULT_BACKEND}"')
        backend = DEFAULT_BACKEND
    backend = backend.strip()

    backends = document.get("backends", {})
    if not isinstance(backends, dict):
        warnings.append('"backends" must be a JSON object; ignoring it')
        backends = {}

    options = backends.get(backend, {})
    if not isinstance(options, dict):
        warnings.append(f'"backends.{backend}" must be a JSON object; ignoring it')
        options = {}

    return Source(backend=backend, options=options, index=0)


# --------------------------------------------------------------------------
# Scalars
# --------------------------------------------------------------------------


def _read_pull_interval(document: dict, warnings: list[str]) -> int:
    value = _sync_value(document, "pullIntervalSeconds", warnings)
    if value is None:
        return DEFAULT_PULL_INTERVAL_SECONDS
    # bool is an int in Python, and `true` is not a number of seconds.
    if isinstance(value, bool) or not isinstance(value, (int, float)) or value < 1:
        warnings.append(
            f'"sync.pullIntervalSeconds" must be a number >= 1; '
            f"using {DEFAULT_PULL_INTERVAL_SECONDS}"
        )
        return DEFAULT_PULL_INTERVAL_SECONDS
    return int(value)


def _read_push_mode(document: dict, warnings: list[str]) -> str:
    value = _sync_value(document, "pushMode", warnings)
    if value is None:
        return DEFAULT_PUSH_MODE
    if not isinstance(value, str) or value not in SUPPORTED_PUSH_MODES:
        warnings.append(f'"sync.pushMode" {value!r} is not supported; writing immediately')
        return DEFAULT_PUSH_MODE
    return value


def _read_palette(document: dict, warnings: list[str]) -> str:
    value = document.get("palette")
    if value is None:
        return DEFAULT_PALETTE
    if not isinstance(value, str) or value not in SUPPORTED_PALETTES:
        warnings.append(
            f'"palette" must be one of {" or ".join(SUPPORTED_PALETTES)}; '
            f'using "{DEFAULT_PALETTE}"'
        )
        return DEFAULT_PALETTE
    return value


def _sync_value(document: dict, key: str, warnings: list[str]):
    sync = document.get("sync", {})
    if not isinstance(sync, dict):
        warnings.append('"sync" must be a JSON object; using defaults')
        return None
    return sync.get(key)


# --------------------------------------------------------------------------
# Backend resolution
# --------------------------------------------------------------------------


def resolve_backend(backend: str, plugin_dir: str, env: dict[str, str] | None = None) -> str:
    """Absolute path of the executable that implements the backend contract.

    A name (`obsidian-markdown`) means the bundled `bin/habitgrid-<name>`;
    anything with a slash is a path to someone else's executable.
    """
    env = os.environ if env is None else env
    if "/" in backend or backend.startswith("~"):
        return _expand(backend, env)
    return os.path.join(plugin_dir, "bin", f"habitgrid-{backend}")


def _expand(path: str, env: dict[str, str]) -> str:
    if path.startswith("~"):
        path = home_dir(env) + path[1:]
    return os.path.abspath(path)


def backend_env(
    source: Source,
    today: str,
    base_env: dict[str, str] | None = None,
    history_days: int = HISTORY_DAYS,
) -> dict[str, str]:
    """The environment a backend is invoked with: our variables on top of ours.

    Backend options travel as environment variables rather than arguments so
    that a backend written in any language can read them without an argument
    parser: `{"file": "..."}` arrives as HABITGRID_OPT_FILE.
    """
    base_env = os.environ if base_env is None else base_env
    result = dict(base_env)
    result["HABITGRID_BACKEND"] = source.backend
    result["HABITGRID_TODAY"] = today
    result["HABITGRID_HISTORY_DAYS"] = str(history_days)

    for key, value in source.options.items():
        if not OPTION_KEY_RE.match(str(key)):
            continue  # cannot become an environment variable name; skip it
        result[ENV_PREFIX + option_key_to_env(str(key))] = option_value_to_env(value)
    return result


def option_key_to_env(key: str) -> str:
    """`apiToken` -> `API_TOKEN`, `file` -> `FILE`, `base-url` -> `BASE_URL`."""
    with_underscores = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "_", key)
    return with_underscores.replace("-", "_").upper()


def option_value_to_env(value) -> str:
    """Scalars become their obvious text; lists and objects become JSON."""
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float, str)):
        return str(value)
    return json.dumps(value, separators=(",", ":"))
