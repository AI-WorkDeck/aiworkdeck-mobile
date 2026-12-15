# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""ios-auth-check's run_with_rerun, run against a fake xcodebuild (dev-board#2343, #244 review).

The re-run must be exactly one attempt: its command line carries neither -retry-tests-on-failure nor
-test-iterations, while the first run keeps them. A test that fails again fails the job; a failure without
any failed test is not re-run.
"""
import json
import os
import re
import stat
import subprocess
import tempfile
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
WORKFLOW = os.path.join(ROOT, ".github", "workflows", "ios-auth-check.yml")
SCRIPT = os.path.join(ROOT, "scripts", "ios-failed-tests.py")

FAKE_XCODEBUILD = """#!/bin/bash
n=$(cat "$SIM/count" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$SIM/count"
printf '%s\\n' "$@" > "$SIM/call-$n.args"
b=$(printf '%s\\n' "$@" | grep -A1 -- -resultBundlePath | tail -1); mkdir -p "$b"
code=$(echo "$CODES" | cut -d, -f$n); exit ${code:-0}
"""
FAKE_XCRUN = """#!/bin/bash
cat "$SIM/results.json"
"""


def results(failed: bool) -> dict:
    return {"testNodes": [{"nodeType": "UI test bundle", "name": "WorkdeckUITests", "children": [
        {"nodeType": "Test Case", "nodeIdentifier": "A/testOne()", "result": "Failed" if failed else "Passed"}]}]}


def function_block() -> str:
    text = open(WORKFLOW).read()
    start = text.index("          RETRY=(")
    end = text.index("\n          }\n", start) + len("\n          }\n")
    return "\n".join(line[10:] for line in text[start:end].splitlines())


class RunWithRerun(unittest.TestCase):
    def run_case(self, codes: str, failed: bool):
        sim = tempfile.mkdtemp()
        bindir = os.path.join(sim, "bin"); os.mkdir(bindir)
        os.makedirs(os.path.join(sim, "ios")); os.makedirs(os.path.join(sim, "scripts"))
        with open(os.path.join(sim, "scripts", "ios-failed-tests.py"), "w") as f:
            f.write(open(SCRIPT).read())
        for name, body in (("xcodebuild", FAKE_XCODEBUILD), ("xcrun", FAKE_XCRUN)):
            path = os.path.join(bindir, name)
            with open(path, "w") as f:
                f.write(body)
            os.chmod(path, os.stat(path).st_mode | stat.S_IEXEC)
        with open(os.path.join(sim, "results.json"), "w") as f:
            json.dump(results(failed), f)
        script = (f"set -eo pipefail\ncd {sim}/ios\nDEVICE_ID=SIM\n{function_block()}\n"
                  f"run_with_rerun {sim}/out/auth-tests.xcresult -only-testing:WorkdeckUITests/A\n")
        env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}", SIM=sim, CODES=codes)
        done = subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True)
        calls = []
        for n in range(1, 5):
            path = os.path.join(sim, f"call-{n}.args")
            if os.path.exists(path):
                calls.append(open(path).read().split("\n"))
        return done, calls

    def test_pass_first_time_no_rerun(self):
        done, calls = self.run_case("0", failed=True)
        self.assertEqual(done.returncode, 0)
        self.assertEqual(len(calls), 1)

    def test_rerun_is_exactly_one_attempt(self):
        done, calls = self.run_case("65,0", failed=True)
        self.assertEqual(done.returncode, 0)
        self.assertEqual(len(calls), 2)
        self.assertIn("-retry-tests-on-failure", calls[0])
        self.assertIn("-test-iterations", calls[0])
        self.assertNotIn("-retry-tests-on-failure", calls[1], "the re-run must not retry inside xcodebuild")
        self.assertNotIn("-test-iterations", calls[1], "the re-run must be exactly one attempt")
        self.assertIn("-only-testing:WorkdeckUITests/A/testOne", calls[1])
        self.assertIn("AWD CI re-run of failed tests: WorkdeckUITests/A/testOne", done.stdout)

    def test_failing_again_fails_the_job(self):
        done, calls = self.run_case("65,65", failed=True)
        self.assertNotEqual(done.returncode, 0)
        self.assertEqual(len(calls), 2)

    def test_non_test_failure_is_not_rerun(self):
        done, calls = self.run_case("65", failed=False)
        self.assertNotEqual(done.returncode, 0)
        self.assertEqual(len(calls), 1)
        self.assertIn("nothing is re-run", done.stdout)


if __name__ == "__main__":
    unittest.main()
