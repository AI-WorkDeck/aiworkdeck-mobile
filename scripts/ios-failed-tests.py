#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Print the failed tests of an xcresult bundle as xcodebuild -only-testing identifiers (dev-board#2343).

Usage: ios-failed-tests.py <bundle.xcresult>    (or: ios-failed-tests.py --json <file> for tests)

Output: one identifier per line, for example WorkdeckUITests/PersonalWorkspaceFlowTests/testSomething.
Exit 0: at least one failed test was found and printed.
Exit 3: the bundle has no failed test, so the run failed for another reason (build error, crash before tests,
        runner problem). The caller must not re-run anything then.
Exit 2: the bundle is missing or could not be read.
"""
import json
import os
import subprocess
import sys


def failed_tests(results: dict) -> list[str]:
    found: list[str] = []

    def walk(node: dict, bundle: str | None) -> None:
        kind = node.get("nodeType")
        if kind in ("Unit test bundle", "UI test bundle"):
            bundle = node.get("name")
        if kind == "Test Case" and node.get("result") == "Failed" and bundle:
            ident = (node.get("nodeIdentifier") or "").removesuffix("()")
            if "/" in ident:
                full = f"{bundle}/{ident}"
                if full not in found:
                    found.append(full)
        for child in node.get("children", []):
            walk(child, bundle)

    for node in results.get("testNodes", []):
        walk(node, None)
    return found


def load(path: str) -> dict:
    out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", path],
                         capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


def main(argv: list[str]) -> int:
    try:
        if len(argv) == 3 and argv[1] == "--json":
            with open(argv[2]) as f:
                results = json.load(f)
        elif len(argv) == 2 and os.path.isdir(argv[1]):
            results = load(argv[1])
        else:
            print(f"no readable xcresult bundle: {' '.join(argv[1:])}", file=sys.stderr)
            return 2
    except (OSError, subprocess.CalledProcessError, json.JSONDecodeError) as error:
        print(f"could not read test results: {error}", file=sys.stderr)
        return 2
    tests = failed_tests(results)
    if not tests:
        print("no failed test in the bundle: the run failed for another reason", file=sys.stderr)
        return 3
    print("\n".join(tests))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
