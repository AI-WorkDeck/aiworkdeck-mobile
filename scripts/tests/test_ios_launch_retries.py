# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scripts/ios-launch-retries.py: the job-summary count of real launch retries (dev-board#2343)."""
import importlib.util
import json
import os
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("ios_launch_retries", os.path.join(os.path.dirname(__file__), "..", "ios-launch-retries.py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def att(name):
    return {"suggestedHumanReadableName": f"{name}_0_ABC", "exportedFileName": "x.txt"}


class LaunchRetries(unittest.TestCase):
    def test_counts_real_retries_and_skips_the_self_test(self):
        root = tempfile.mkdtemp()
        os.makedirs(os.path.join(root, "dark"))
        with open(os.path.join(root, "manifest.json"), "w") as f:
            json.dump([{"testIdentifier": "AWDUITestCaseSelfTests/testFirstAttemptAbsorbsOnlyTheLostProcessIssue()", "attachments": [att("launch retried")]},
                       {"testIdentifier": "CaptureContinuityTests/testAudio()", "attachments": [att("launch retried"), att("Audio capture 1")]}], f)
        with open(os.path.join(root, "dark", "manifest.json"), "w") as f:
            json.dump([{"testIdentifier": "FirmFixtureShotsTests/testReviews()", "attachments": [att("launch retried")]}], f)
        self.assertEqual(sorted(mod.retries(root)), ["CaptureContinuityTests/testAudio()", "FirmFixtureShotsTests/testReviews()"])

    def test_missing_directory_counts_zero(self):
        self.assertEqual(mod.main(["x", "/no/such/dir"]), 0)


if __name__ == "__main__":
    unittest.main()
