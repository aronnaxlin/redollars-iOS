#!/usr/bin/env python3
"""Local checks for MARKETING_VERSION bump and release decisions."""

from __future__ import annotations

import unittest

from marketing_version import (
    VersionError,
    app_source_changes,
    check_pull_request,
    decide_release,
    is_app_source,
    parse_marketing_version,
)


PROJECT_YML = """
targets:
  ReDollars:
    settings:
      base:
        MARKETING_VERSION: "1.3.1"
        CURRENT_PROJECT_VERSION: "1"
"""


class ParseTests(unittest.TestCase):
    def test_reads_quoted_version(self) -> None:
        self.assertEqual(parse_marketing_version(PROJECT_YML), "1.3.1")

    def test_rejects_missing_version(self) -> None:
        with self.assertRaises(VersionError):
            parse_marketing_version("CURRENT_PROJECT_VERSION: \"1\"\n")


class PathTests(unittest.TestCase):
    def test_app_sources(self) -> None:
        self.assertTrue(is_app_source("ReDollars/Features/Chat/ChatScreen.swift"))
        self.assertTrue(is_app_source("project.yml"))
        self.assertTrue(is_app_source("ReDollars/Info.plist"))

    def test_exempt_paths(self) -> None:
        for path in (
            "README.md",
            "AGENTS.md",
            "ReDollars/Features/Listen/NOTICE.md",
            "ReDollarsTests/SendPathTests.swift",
            "ReDollarsUITests/ComposerKeyboardTests.swift",
            ".github/workflows/test.yml",
            ".gitignore",
        ):
            self.assertFalse(is_app_source(path), path)

    def test_mixed_pr_lists_only_app_sources(self) -> None:
        self.assertEqual(
            app_source_changes(
                [
                    "README.md",
                    "ReDollars/App/ReDollarsApp.swift",
                    ".github/workflows/test.yml",
                ]
            ),
            ["ReDollars/App/ReDollarsApp.swift"],
        )


class PullRequestTests(unittest.TestCase):
    def test_docs_tests_ci_are_exempt(self) -> None:
        check_pull_request(
            "1.3.1",
            "1.3.1",
            ["AGENTS.md", "ReDollarsTests/SendPathTests.swift", ".github/workflows/test.yml"],
        )

    def test_app_change_without_bump_fails(self) -> None:
        with self.assertRaises(VersionError):
            check_pull_request(
                "1.3.1",
                "1.3.1",
                ["ReDollars/Features/Chat/ChatScreen.swift"],
            )

    def test_app_change_with_bump_passes(self) -> None:
        check_pull_request(
            "1.3.1",
            "1.3.2",
            ["ReDollars/Features/Chat/ChatScreen.swift", "project.yml"],
        )

    def test_version_must_increase(self) -> None:
        with self.assertRaises(VersionError):
            check_pull_request(
                "1.3.1",
                "1.3.0",
                ["project.yml"],
            )


class ReleaseTests(unittest.TestCase):
    def test_dispatch_rebuilds_existing_version(self) -> None:
        self.assertEqual(
            decide_release(
                event_name="workflow_dispatch",
                before_version=None,
                after_version="1.3.1",
                paths=[],
                tag_exists=True,
            ),
            "publish",
        )

    def test_new_version_publishes(self) -> None:
        self.assertEqual(
            decide_release(
                event_name="push",
                before_version="1.3.1",
                after_version="1.3.2",
                paths=["ReDollars/App/ReDollarsApp.swift", "project.yml"],
                tag_exists=False,
            ),
            "publish",
        )

    def test_existing_tag_skips(self) -> None:
        self.assertEqual(
            decide_release(
                event_name="push",
                before_version="1.3.1",
                after_version="1.3.2",
                paths=["project.yml"],
                tag_exists=True,
            ),
            "skip",
        )

    def test_project_yml_without_bump_skips(self) -> None:
        self.assertEqual(
            decide_release(
                event_name="push",
                before_version="1.3.1",
                after_version="1.3.1",
                paths=["project.yml"],
                tag_exists=True,
            ),
            "skip",
        )

    def test_project_yml_pr_without_bump_fails(self) -> None:
        with self.assertRaises(VersionError):
            check_pull_request("1.3.1", "1.3.1", ["project.yml"])

    def test_user_facing_without_bump_fails(self) -> None:
        with self.assertRaises(VersionError):
            decide_release(
                event_name="push",
                before_version="1.3.1",
                after_version="1.3.1",
                paths=["ReDollars/Features/Chat/ChatScreen.swift"],
                tag_exists=True,
            )

    def test_ci_only_push_skips(self) -> None:
        self.assertEqual(
            decide_release(
                event_name="push",
                before_version="1.3.1",
                after_version="1.3.1",
                paths=[".github/workflows/build-ipa.yml", "AGENTS.md"],
                tag_exists=True,
            ),
            "skip",
        )


if __name__ == "__main__":
    unittest.main()
