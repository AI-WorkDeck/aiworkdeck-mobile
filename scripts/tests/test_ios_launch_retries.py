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

    def test_unexpected_manifest_shapes_count_zero_and_do_not_crash(self):
        # #243 review nit: valid JSON that is not a list (or odd entries) must not fail the Export step.
        for body in ({"testIdentifier": "A/b()"}, "text", 3, None, [1, "x", None, {"attachments": "no"}, {"attachments": [1, None]}]):
            root = tempfile.mkdtemp()
            with open(os.path.join(root, "manifest.json"), "w") as f:
                json.dump(body, f)
            self.assertEqual(mod.retries(root), [], body)
            self.assertEqual(mod.main(["x", root]), 0)

    def test_any_unreadable_manifest_reports_unknown_and_exits_zero(self):
        # #245 review: a non-string testIdentifier or a non-UTF-8 manifest must not fail the Export step.
        import contextlib
        import io
        for raw in (b'[{"testIdentifier": 5, "attachments": [{"suggestedHumanReadableName": "launch retried_0"}]}]',
                    b"\xff\xfe[]"):
            root = tempfile.mkdtemp()
            with open(os.path.join(root, "manifest.json"), "wb") as f:
                f.write(raw)
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                code = mod.main(["x", root])
            self.assertEqual(code, 0, raw)
            self.assertIn("Launch retries: unknown (manifest unreadable", out.getvalue(), raw)

    def test_missing_directory_counts_zero(self):
        self.assertEqual(mod.main(["x", "/no/such/dir"]), 0)


if __name__ == "__main__":
    unittest.main()
