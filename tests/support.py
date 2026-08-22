"""Shared setup for the Python test suites: import path and a runner."""

from __future__ import annotations

import os
import sys
import unittest

PLUGIN_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN_DIR = os.path.join(PLUGIN_DIR, "bin")
FIXTURES_DIR = os.path.join(PLUGIN_DIR, "tests", "fixtures")

sys.path.insert(0, os.path.join(PLUGIN_DIR, "lib"))


def run() -> None:
    """Run the calling module's tests and report a count tests/run can add up."""
    result = unittest.main(exit=False, module="__main__", verbosity=2).result
    print(f"# checks: {result.testsRun}")
    sys.exit(0 if result.wasSuccessful() else 1)
