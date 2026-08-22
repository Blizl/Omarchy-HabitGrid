#!/usr/bin/env python3
"""~/.config/habitgrid/config.json: defaults, tolerance, backend resolution."""

from __future__ import annotations

import json
import os
import tempfile
import unittest

import support

import habitgrid_config as configuration

PLUGIN_DIR = support.PLUGIN_DIR


class ConfigFileTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.mkdtemp(prefix="habitgrid-config-test.")
        self.path = os.path.join(self.directory, "config.json")

    def write(self, document) -> str:
        with open(self.path, "w", encoding="utf-8") as handle:
            handle.write(document if isinstance(document, str) else json.dumps(document))
        return self.path

    def test_a_missing_file_is_all_defaults(self):
        config = configuration.load(os.path.join(self.directory, "absent.json"))
        self.assertFalse(config.exists)
        self.assertEqual("obsidian-markdown", config.backend)
        self.assertEqual({}, config.options)
        self.assertEqual(30, config.pull_interval_seconds)
        self.assertEqual("immediate", config.push_mode)
        self.assertEqual((), config.warnings)

    def test_reads_a_full_config(self):
        config = configuration.load(self.write({
            "backend": "obsidian-markdown",
            "backends": {"obsidian-markdown": {"file": "~/Vault/Habits.md"}},
            "sync": {"pullIntervalSeconds": 15, "pushMode": "immediate"},
        }))
        self.assertTrue(config.exists)
        self.assertEqual("obsidian-markdown", config.backend)
        self.assertEqual({"file": "~/Vault/Habits.md"}, config.options)
        self.assertEqual(15, config.pull_interval_seconds)
        self.assertEqual((), config.warnings)

    def test_only_the_selected_backends_options_are_read(self):
        config = configuration.load(self.write({
            "backend": "rest",
            "backends": {
                "obsidian-markdown": {"file": "/tmp/a.md"},
                "rest": {"baseUrl": "https://example.test"},
            },
        }))
        self.assertEqual({"baseUrl": "https://example.test"}, config.options)

    def test_an_empty_file_is_defaults(self):
        config = configuration.load(self.write(""))
        self.assertEqual("obsidian-markdown", config.backend)
        self.assertEqual((), config.warnings)

    def test_broken_json_warns_and_falls_back(self):
        config = configuration.load(self.write("{ this is not json"))
        self.assertEqual("obsidian-markdown", config.backend)
        self.assertEqual(1, len(config.warnings))
        self.assertIn("not valid JSON", config.warnings[0])

    def test_a_json_array_warns_and_falls_back(self):
        config = configuration.load(self.write([1, 2, 3]))
        self.assertIn("must be a JSON object", config.warnings[0])

    def test_partial_sync_keeps_the_other_default(self):
        config = configuration.load(self.write({"sync": {"pullIntervalSeconds": 5}}))
        self.assertEqual(5, config.pull_interval_seconds)
        self.assertEqual("immediate", config.push_mode)
        self.assertEqual((), config.warnings)

    def test_a_nonsense_pull_interval_warns_and_falls_back(self):
        for value in (0, -3, "soon", True, None):
            config = configuration.load(self.write({"sync": {"pullIntervalSeconds": value}}))
            if value is None:
                self.assertEqual(30, config.pull_interval_seconds)
                continue
            self.assertEqual(30, config.pull_interval_seconds, f"for {value!r}")
            self.assertTrue(config.warnings, f"expected a warning for {value!r}")

    def test_an_unsupported_push_mode_warns_and_writes_immediately(self):
        config = configuration.load(self.write({"sync": {"pushMode": "batched"}}))
        self.assertEqual("immediate", config.push_mode)
        self.assertIn("not supported", config.warnings[0])

    def test_an_empty_backend_name_warns_and_falls_back(self):
        config = configuration.load(self.write({"backend": "   "}))
        self.assertEqual("obsidian-markdown", config.backend)
        self.assertTrue(config.warnings)

    def test_backends_of_the_wrong_type_are_ignored(self):
        config = configuration.load(self.write({"backends": "nope"}))
        self.assertEqual({}, config.options)
        self.assertTrue(config.warnings)

    def test_the_palette_defaults_to_github(self):
        self.assertEqual("github", configuration.load(self.write({})).palette)

    def test_the_theme_palette_is_accepted(self):
        config = configuration.load(self.write({"palette": "theme"}))
        self.assertEqual("theme", config.palette)
        self.assertEqual((), config.warnings)

    def test_an_unknown_palette_warns_and_falls_back(self):
        for value in ("solarized", "", 7, True, None):
            config = configuration.load(self.write({"palette": value}))
            self.assertEqual("github", config.palette, f"for {value!r}")
            if value is not None:
                self.assertTrue(config.warnings, f"expected a warning for {value!r}")

    def test_the_palette_is_reported_to_the_panel(self):
        config = configuration.load(self.write({"palette": "theme"}))
        self.assertEqual("theme", config.to_dict()["palette"])


class SourcesTest(unittest.TestCase):
    """The `sources` array, and the single-backend shape it replaced."""

    def setUp(self):
        self.directory = tempfile.mkdtemp(prefix="habitgrid-sources-test.")
        self.path = os.path.join(self.directory, "config.json")

    def write(self, document) -> str:
        with open(self.path, "w", encoding="utf-8") as handle:
            json.dump(document, handle)
        return self.path

    def test_reads_an_ordered_list_of_sources(self):
        config = configuration.load(self.write({
            "sources": [
                {"backend": "obsidian-markdown", "file": "~/Habits.md"},
                {"backend": "github-contributions", "username": "octocat"},
            ]
        }))
        self.assertEqual(["obsidian-markdown", "github-contributions"],
                         [source.backend for source in config.sources])
        self.assertEqual([0, 1], [source.index for source in config.sources])
        self.assertEqual({"file": "~/Habits.md"}, config.sources[0].options)
        self.assertEqual({"username": "octocat"}, config.sources[1].options)
        self.assertEqual((), config.warnings)

    def test_the_old_single_backend_shape_still_works(self):
        config = configuration.load(self.write({
            "backend": "obsidian-markdown",
            "backends": {"obsidian-markdown": {"file": "/tmp/a.md"}},
        }))
        self.assertEqual(1, len(config.sources))
        self.assertEqual("obsidian-markdown", config.sources[0].backend)
        self.assertEqual({"file": "/tmp/a.md"}, config.sources[0].options)
        self.assertEqual("obsidian-markdown", config.backend)
        self.assertEqual({"file": "/tmp/a.md"}, config.options)

    def test_no_config_at_all_is_one_default_source(self):
        config = configuration.load(os.path.join(self.directory, "absent.json"))
        self.assertEqual(1, len(config.sources))
        self.assertEqual("obsidian-markdown", config.sources[0].backend)

    def test_habits_you_can_log_come_first(self):
        config = configuration.load(self.write({
            "sources": [
                {"backend": "github-contributions", "username": "octocat"},
                {"backend": "obsidian-markdown", "file": "~/Habits.md"},
            ]
        }))
        # Config order is preserved for routing...
        self.assertEqual([0, 1], [source.index for source in config.sources])
        # ...but the chip row leads with the writable source.
        self.assertEqual(["obsidian-markdown", "github-contributions"],
                         [source.backend for source in config.display_sources])

    def test_a_source_without_a_backend_is_skipped_with_a_warning(self):
        config = configuration.load(self.write({
            "sources": [{"file": "~/Habits.md"}, {"backend": "obsidian-markdown"}]
        }))
        self.assertEqual(["obsidian-markdown"], [s.backend for s in config.sources])
        self.assertTrue(config.warnings)

    def test_an_unusable_sources_array_falls_back_to_the_default(self):
        for value in ("nope", [], [{"nothing": 1}]):
            config = configuration.load(self.write({"sources": value}))
            self.assertEqual(["obsidian-markdown"], [s.backend for s in config.sources])
            self.assertTrue(config.warnings, f"expected a warning for {value!r}")

    def test_four_sources_are_allowed(self):
        config = configuration.load(self.write({
            "sources": [{"backend": f"b{i}"} for i in range(4)]
        }))
        self.assertFalse(config.too_many_sources)

    def test_a_fifth_source_is_a_config_error_not_a_truncation(self):
        config = configuration.load(self.write({
            "sources": [{"backend": f"b{i}"} for i in range(5)]
        }))
        self.assertTrue(config.too_many_sources)
        self.assertEqual(5, len(config.sources), "nothing is silently dropped")


class ConfigPathTest(unittest.TestCase):
    def test_follows_xdg_config_home(self):
        path = configuration.config_path({"XDG_CONFIG_HOME": "/xdg", "HOME": "/home/me"})
        self.assertEqual("/xdg/habitgrid/config.json", path)

    def test_falls_back_to_home_dot_config(self):
        path = configuration.config_path({"HOME": "/home/me"})
        self.assertEqual("/home/me/.config/habitgrid/config.json", path)


class ResolveBackendTest(unittest.TestCase):
    def test_a_bare_name_means_a_bundled_backend(self):
        resolved = configuration.resolve_backend("obsidian-markdown", "/plugins/habitgrid")
        self.assertEqual("/plugins/habitgrid/bin/habitgrid-obsidian-markdown", resolved)

    def test_the_bundled_markdown_backend_really_exists(self):
        resolved = configuration.resolve_backend("obsidian-markdown", PLUGIN_DIR)
        self.assertTrue(os.access(resolved, os.X_OK), f"{resolved} should be executable")

    def test_a_path_means_someone_elses_executable(self):
        resolved = configuration.resolve_backend("/opt/mine/habits", "/plugins/habitgrid")
        self.assertEqual("/opt/mine/habits", resolved)

    def test_a_tilde_path_is_expanded(self):
        resolved = configuration.resolve_backend(
            "~/bin/habits", "/plugins/habitgrid", {"HOME": "/home/me"}
        )
        self.assertEqual("/home/me/bin/habits", resolved)


class BackendEnvTest(unittest.TestCase):
    def build(self, options: dict) -> dict:
        source = configuration.Source(backend="demo", options=options)
        return configuration.backend_env(source, "2026-08-21", base_env={"PATH": "/usr/bin"})

    def test_passes_our_own_variables(self):
        environment = self.build({})
        self.assertEqual("demo", environment["HABITGRID_BACKEND"])
        self.assertEqual("2026-08-21", environment["HABITGRID_TODAY"])
        self.assertEqual("371", environment["HABITGRID_HISTORY_DAYS"])
        self.assertEqual("/usr/bin", environment["PATH"], "the base environment survives")

    def test_options_become_prefixed_variables(self):
        environment = self.build({"file": "/tmp/Habits.md"})
        self.assertEqual("/tmp/Habits.md", environment["HABITGRID_OPT_FILE"])

    def test_camel_case_and_dashes_become_snake_case(self):
        environment = self.build({"apiToken": "abc", "base-url": "https://x.test"})
        self.assertEqual("abc", environment["HABITGRID_OPT_API_TOKEN"])
        self.assertEqual("https://x.test", environment["HABITGRID_OPT_BASE_URL"])

    def test_scalar_values_are_written_plainly(self):
        environment = self.build({"timeout": 12, "ratio": 1.5, "quiet": True, "loud": False})
        self.assertEqual("12", environment["HABITGRID_OPT_TIMEOUT"])
        self.assertEqual("1.5", environment["HABITGRID_OPT_RATIO"])
        self.assertEqual("true", environment["HABITGRID_OPT_QUIET"])
        self.assertEqual("false", environment["HABITGRID_OPT_LOUD"])

    def test_structured_values_become_json(self):
        environment = self.build({"tags": ["a", "b"], "map": {"k": 1}})
        self.assertEqual('["a","b"]', environment["HABITGRID_OPT_TAGS"])
        self.assertEqual('{"k":1}', environment["HABITGRID_OPT_MAP"])

    def test_keys_that_cannot_be_variable_names_are_skipped(self):
        environment = self.build({"not a name!": "x", "9lives": "y", "ok": "z"})
        self.assertEqual("z", environment["HABITGRID_OPT_OK"])
        self.assertNotIn("HABITGRID_OPT_9LIVES", environment)
        for key in environment:
            self.assertNotIn(" ", key)


if __name__ == "__main__":
    support.run()
