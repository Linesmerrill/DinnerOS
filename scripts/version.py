#!/usr/bin/env python3
"""The app's version: VERSION at the repo root is the source of truth.

Xcode can't read a file, so ios/Config/Shared.xcconfig's MARKETING_VERSION is written from it.

    python3 scripts/version.py                 # print the version
    python3 scripts/version.py check           # fail if the xcconfig disagrees with VERSION
    python3 scripts/version.py sync            # write VERSION into the xcconfig
    python3 scripts/version.py set 1.2.0       # set both
    python3 scripts/version.py bump patch      # 1.1.0 -> 1.1.1 (or minor, major); sets both
    make version-bump PART=minor

The build number is not here: CI sets it from TestFlight's latest build.
Patch bumps after a release happen in CI (ios/fastlane/version_policy.rb).
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VERSION_FILE = os.path.join(ROOT, "VERSION")
XCCONFIG = os.path.join(ROOT, "ios", "Config", "Shared.xcconfig")

SEMVER = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$")
MARKETING_LINE = re.compile(r"^(\s*MARKETING_VERSION\s*=\s*)(\S*)(.*)$", re.MULTILINE)
PARTS = ("major", "minor", "patch")


class VersionError(Exception):
    """A problem a person can fix, with a plain message."""


def parse(text):
    """'1.2.3' -> (1, 2, 3). Raises VersionError for anything else."""
    value = text.strip()
    match = SEMVER.match(value)
    if not match:
        raise VersionError(f"VERSION must look like 1.2.3, not {value!r}")
    return tuple(int(n) for n in match.groups())


def bump(version, part):
    """The next version: patch 1.1.0 -> 1.1.1, minor -> 1.2.0, major -> 2.0.0."""
    major, minor, patch = parse(version)
    if part == "major":
        return f"{major + 1}.0.0"
    if part == "minor":
        return f"{major}.{minor + 1}.0"
    if part == "patch":
        return f"{major}.{minor}.{patch + 1}"
    raise VersionError(f"Bump patch, minor or major, not {part!r}")


def read_version(path=VERSION_FILE):
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        raise VersionError(f"No VERSION file at {path}") from None
    parse(text)
    return text.strip()


def write_version(version, path=VERSION_FILE):
    parse(version)
    with open(path, "w", encoding="utf-8") as f:
        f.write(version + "\n")


def marketing_version(xcconfig_text):
    """The xcconfig's MARKETING_VERSION, or None when it has none."""
    match = MARKETING_LINE.search(xcconfig_text)
    return match.group(2) if match else None


def with_marketing_version(xcconfig_text, version):
    """The xcconfig text with MARKETING_VERSION set to version."""
    if marketing_version(xcconfig_text) is None:
        raise VersionError("Shared.xcconfig has no MARKETING_VERSION line")
    return MARKETING_LINE.sub(lambda m: m.group(1) + version + m.group(3), xcconfig_text, count=1)


def mismatch(version, xcconfig_text):
    """A plain sentence naming the disagreement, or None when they match."""
    found = marketing_version(xcconfig_text)
    if found is None:
        return "ios/Config/Shared.xcconfig has no MARKETING_VERSION line."
    if found != version:
        return (f"VERSION says {version}, but ios/Config/Shared.xcconfig's MARKETING_VERSION says {found}. "
                "Run: python3 scripts/version.py sync")
    return None


def sync(version, xcconfig_path=XCCONFIG):
    with open(xcconfig_path, encoding="utf-8") as f:
        text = f.read()
    updated = with_marketing_version(text, version)
    if updated != text:
        with open(xcconfig_path, "w", encoding="utf-8") as f:
            f.write(updated)


def main(argv, version_path=VERSION_FILE, xcconfig_path=XCCONFIG, out=sys.stdout):
    command = argv[0] if argv else "show"
    try:
        if command == "show":
            print(read_version(version_path), file=out)
        elif command == "check":
            version = read_version(version_path)
            with open(xcconfig_path, encoding="utf-8") as f:
                problem = mismatch(version, f.read())
            if problem:
                print(problem, file=sys.stderr)
                return 1
            print(f"Version {version}: VERSION and Shared.xcconfig agree.", file=out)
        elif command == "sync":
            version = read_version(version_path)
            sync(version, xcconfig_path)
            print(version, file=out)
        elif command == "set" and len(argv) == 2:
            parse(argv[1])
            write_version(argv[1].strip(), version_path)
            sync(argv[1].strip(), xcconfig_path)
            print(argv[1].strip(), file=out)
        elif command == "bump" and len(argv) == 2:
            new = bump(read_version(version_path), argv[1])
            write_version(new, version_path)
            sync(new, xcconfig_path)
            print(new, file=out)
        else:
            print(__doc__.strip(), file=sys.stderr)
            return 2
    except VersionError as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
