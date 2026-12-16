#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Count real launch retries in exported UI-test attachments, for the job summary (dev-board#2343).

Usage: ios-launch-retries.py <attachments-dir>
Reads every manifest.json under the directory (xcresulttool export attachments) and counts the "launch retried"
attachments that AWDUITestCase.launchReady adds, leaving out AWDUITestCaseSelfTests, which trigger it on purpose.
Prints a short Markdown block; always exits 0 (a summary must never fail the job).
"""
import json
import os
import sys


def retries(root: str) -> list[str]:
    found = []
    for folder, _, files in os.walk(root):
        if "manifest.json" not in files:
            continue
        try:
            with open(os.path.join(folder, "manifest.json")) as f:
                manifest = json.load(f)
        except (OSError, json.JSONDecodeError):
            continue
        # A summary must never fail the job: skip a manifest or entry that is not the expected shape.
        if not isinstance(manifest, list):
            continue
        for test in manifest:
            if not isinstance(test, dict):
                continue
            ident = test.get("testIdentifier", "")
            if ident.startswith("AWDUITestCaseSelfTests/"):
                continue
            attachments = test.get("attachments", [])
            for attachment in attachments if isinstance(attachments, list) else []:
                if isinstance(attachment, dict) and str(attachment.get("suggestedHumanReadableName", "")).startswith("launch retried"):
                    found.append(ident)
    return found


def main(argv: list[str]) -> int:
    root = argv[1] if len(argv) > 1 else "."
    try:
        found = retries(root) if os.path.isdir(root) else []
    except Exception as error:  # noqa: BLE001 - the summary must never fail the Export step (#245 review)
        print(f"### Launch retries: unknown (manifest unreadable: {type(error).__name__})")
        return 0
    print(f"### Launch retries (XCTest lost the app): {len(found)}")
    for ident in found:
        print(f"- {ident}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
