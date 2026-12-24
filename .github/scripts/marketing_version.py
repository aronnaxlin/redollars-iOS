#!/usr/bin/env python3
"""Enforce MARKETING_VERSION bumps for user-facing changes and IPA releases."""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from typing import Iterable, Sequence

VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")
MARKETING_VERSION_RE = re.compile(
    r'^[ \t]*MARKETING_VERSION:[ \t]*"([^"]+)"[ \t]*$', re.MULTILINE
)

APP_SOURCE_PREFIXES = ("ReDollars/",)
APP_SOURCE_FILES = frozenset({"project.yml"})
EXEMPT_PREFIXES = (
    ".github/",
    "ReDollarsTests/",
    "ReDollarsUITests/",
)
EXEMPT_FILES = frozenset(
    {
        "AGENTS.md",
        "LICENSE",
        "README.md",
        ".gitignore",
        ".swiftlint.yml",
        ".swiftlint-baseline.json",
    }
)
ZERO_SHA = "0" * 40


class VersionError(Exception):
    pass


def parse_marketing_version(project_yml: str) -> str:
    matches = MARKETING_VERSION_RE.findall(project_yml)
    if len(matches) != 1:
        raise VersionError(
            f"expected exactly one MARKETING_VERSION in project.yml, found {len(matches)}"
        )
    version = matches[0]
    if not VERSION_RE.fullmatch(version):
        raise VersionError(f"MARKETING_VERSION must be x.y.z, got {version!r}")
    return version


def version_tuple(version: str) -> tuple[int, int, int]:
    if not VERSION_RE.fullmatch(version):
        raise VersionError(f"MARKETING_VERSION must be x.y.z, got {version!r}")
    major, minor, patch = version.split(".")
    return int(major), int(minor), int(patch)


def is_exempt_path(path: str) -> bool:
    if path in EXEMPT_FILES or path.endswith(".md"):
        return True
    return path.startswith(EXEMPT_PREFIXES)


def is_user_facing_path(path: str) -> bool:
    if is_exempt_path(path):
        return False
    return path.startswith(APP_SOURCE_PREFIXES)


def is_app_source(path: str) -> bool:
    if is_exempt_path(path):
        return False
    if path in APP_SOURCE_FILES:
        return True
    return is_user_facing_path(path)


def app_source_changes(paths: Iterable[str]) -> list[str]:
    return sorted({path for path in paths if is_app_source(path)})


def user_facing_changes(paths: Iterable[str]) -> list[str]:
    return sorted({path for path in paths if is_user_facing_path(path)})


def project_yml_changed(paths: Iterable[str]) -> bool:
    return "project.yml" in set(paths)


def read_project_yml(ref: str | None = None) -> str:
    if ref is None:
        with open("project.yml", encoding="utf-8") as handle:
            return handle.read()
    result = subprocess.run(
        ["git", "show", f"{ref}:project.yml"],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise VersionError(f"could not read project.yml at {ref}: {result.stderr.strip()}")
    return result.stdout


def git_changed_files(base: str, head: str) -> list[str]:
    result = subprocess.run(
        ["git", "diff", "--name-only", f"{base}...{head}"],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        # Fall back to a two-dot diff for push events where merge-base is unused.
        result = subprocess.run(
            ["git", "diff", "--name-only", base, head],
            check=True,
            capture_output=True,
            text=True,
        )
    return [line for line in result.stdout.splitlines() if line]


def git_changed_files_between(before: str, after: str) -> list[str]:
    result = subprocess.run(
        ["git", "diff", "--name-only", before, after],
        check=True,
        capture_output=True,
        text=True,
    )
    return [line for line in result.stdout.splitlines() if line]


def write_output(name: str, value: str) -> None:
    output_path = os.environ.get("GITHUB_OUTPUT")
    if output_path:
        with open(output_path, "a", encoding="utf-8") as handle:
            handle.write(f"{name}={value}\n")
    print(f"{name}={value}")


def check_pull_request(base_version: str, head_version: str, paths: Sequence[str]) -> None:
    sources = app_source_changes(paths)
    if not sources:
        print("No app sources changed; version bump is not required.")
        return
    if version_tuple(head_version) <= version_tuple(base_version):
        listed = "\n".join(f"  - {path}" for path in sources)
        raise VersionError(
            "This PR changes app sources, so MARKETING_VERSION in project.yml "
            f"must be bumped above main ({base_version}). "
            f"Current value is {head_version}.\n"
            f"Changed app sources:\n{listed}"
        )
    print(
        f"App sources changed and MARKETING_VERSION bumped from {base_version} "
        f"to {head_version}."
    )


def decide_release(
    *,
    event_name: str,
    before_version: str | None,
    after_version: str,
    paths: Sequence[str],
    tag_exists: bool,
) -> str:
    """Return 'publish' or 'skip'. Raise VersionError to fail the job."""
    if event_name == "workflow_dispatch":
        print(
            f"workflow_dispatch: rebuilding already published version {after_version}."
        )
        return "publish"

    sources = user_facing_changes(paths)
    version_bumped = (
        before_version is not None
        and version_tuple(after_version) > version_tuple(before_version)
    )

    if sources and not version_bumped:
        listed = "\n".join(f"  - {path}" for path in sources)
        previous = before_version or "(unknown)"
        raise VersionError(
            "User-facing change landed on main without bumping MARKETING_VERSION "
            f"above {previous}. Current value is {after_version}.\n"
            f"Changed app sources:\n{listed}"
        )

    if version_bumped and not tag_exists:
        print(
            f"MARKETING_VERSION is new ({before_version} -> {after_version}) "
            f"and tag v{after_version} does not exist; publishing."
        )
        return "publish"

    if project_yml_changed(paths) and not version_bumped:
        print(
            "project.yml changed but MARKETING_VERSION did not; skipping publish."
        )
        return "skip"

    if tag_exists:
        print(
            f"Tag v{after_version} already exists; skipping publish. "
            "Use workflow_dispatch to rebuild that release."
        )
        return "skip"

    print("No new MARKETING_VERSION to publish; skipping.")
    return "skip"


def cmd_pr(args: argparse.Namespace) -> int:
    base_ref = args.base_ref
    head_ref = args.head_ref
    paths = git_changed_files(base_ref, head_ref)
    base_version = parse_marketing_version(read_project_yml(base_ref))
    head_version = parse_marketing_version(read_project_yml(head_ref))
    print(f"Base {base_ref}: {base_version}")
    print(f"Head {head_ref}: {head_version}")
    print("Changed files:")
    for path in paths:
        print(f"  - {path}")
    check_pull_request(base_version, head_version, paths)
    return 0


def cmd_release(args: argparse.Namespace) -> int:
    after_version = parse_marketing_version(read_project_yml())
    write_output("app_version", after_version)

    if args.event_name == "workflow_dispatch":
        decision = decide_release(
            event_name=args.event_name,
            before_version=None,
            after_version=after_version,
            paths=[],
            tag_exists=args.tag_exists,
        )
        write_output("should_publish", "true" if decision == "publish" else "false")
        return 0

    before = args.before
    if not before or before == ZERO_SHA:
        raise VersionError("push to main is missing a usable before SHA")

    paths = git_changed_files_between(before, args.after)
    before_version = parse_marketing_version(read_project_yml(before))
    print(f"Before {before}: {before_version}")
    print(f"After {args.after}: {after_version}")
    print("Changed files:")
    for path in paths:
        print(f"  - {path}")

    decision = decide_release(
        event_name=args.event_name,
        before_version=before_version,
        after_version=after_version,
        paths=paths,
        tag_exists=args.tag_exists,
    )
    write_output("should_publish", "true" if decision == "publish" else "false")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    pr = sub.add_parser("pr", help="Fail a PR that changes app sources without a bump")
    pr.add_argument("--base-ref", required=True)
    pr.add_argument("--head-ref", default="HEAD")
    pr.set_defaults(func=cmd_pr)

    release = sub.add_parser("release", help="Decide whether Build IPA should publish")
    release.add_argument("--event-name", required=True)
    release.add_argument("--before", default="")
    release.add_argument("--after", default="HEAD")
    release.add_argument(
        "--tag-exists",
        action=argparse.BooleanOptionalAction,
        default=False,
    )
    release.set_defaults(func=cmd_release)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except VersionError as error:
        print(f"::error::{error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
