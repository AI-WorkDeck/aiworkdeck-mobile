# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scripts/ios-failed-tests.py: which tests the CI re-run may repeat (dev-board#2343)."""
import importlib.util
import json
import os
import tempfile
import unittest

HERE = os.path.dirname(__file__)
spec = importlib.util.spec_from_file_location("ios_failed_tests", os.path.join(HERE, "..", "ios-failed-tests.py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def case(cls, method, result):
    return {"nodeType": "Test Case", "name": f"{method}()", "nodeIdentifier": f"{cls}/{method}()", "result": result}


def results(*cases, bundle="WorkdeckUITests", kind="UI test bundle"):
    return {"testNodes": [{"nodeType": "Test Plan", "children": [
        {"nodeType": kind, "name": bundle, "children": [{"nodeType": "Test Suite", "name": "S", "children": list(cases)}]}]}]}


class FailedTests(unittest.TestCase):
    def test_only_failed_cases_with_bundle_prefix(self):
        r = results(case("A", "testOne", "Failed"), case("A", "testTwo", "Passed"), case("B", "testThree", "Skipped"))
        self.assertEqual(mod.failed_tests(r), ["WorkdeckUITests/A/testOne"])

    def test_unit_bundle_and_duplicates(self):
        r = results(case("U", "testX", "Failed"), case("U", "testX", "Failed"), bundle="WorkdeckTests", kind="Unit test bundle")
        self.assertEqual(mod.failed_tests(r), ["WorkdeckTests/U/testX"])

    def test_exit_codes(self):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            json.dump(results(case("A", "testOne", "Passed")), f)
        self.assertEqual(mod.main(["x", "--json", f.name]), 3, "no failed test: the run failed for another reason")
        with open(f.name, "w") as g:
            json.dump(results(case("A", "testOne", "Failed")), g)
        self.assertEqual(mod.main(["x", "--json", f.name]), 0)
        os.unlink(f.name)
        self.assertEqual(mod.main(["x", "/no/such.xcresult"]), 2)


if __name__ == "__main__":
    unittest.main()
