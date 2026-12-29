import contextlib
import importlib.util
import io
from pathlib import Path
import unittest
from unittest.mock import mock_open, patch


spec = importlib.util.spec_from_file_location(
    "asc_listing", Path(__file__).resolve().parents[1] / "asc-listing.py")
asc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(asc)


def info(identifier, **attributes):
    return {"type": "appInfos", "id": identifier, "attributes": attributes}


# Only the observed states and ordering are retained; IDs are synthetic.
LIVE = info("live", appStoreState="READY_FOR_SALE", state="READY_FOR_DISTRIBUTION")
REJECTED = info("editable", appStoreState="DEVELOPER_REJECTED", state="DEVELOPER_REJECTED")


class VersionTests(unittest.TestCase):
    def test_version_of_the_build_is_used_for_the_store_record(self):
        with patch.dict(asc.os.environ, {"AWD_IOS_VERSION": "9.8.7"}):
            self.assertEqual(asc.marketing_version(), "9.8.7")
        with patch.dict(asc.os.environ, {"AWD_IOS_VERSION": "9.8-beta"}), self.assertRaises(SystemExit):
            asc.marketing_version()

    def test_a_build_of_another_version_is_not_attached(self):
        calls = []

        def call(_tok, method, path, body=None):
            calls.append(method)
            if path.startswith("/apps/"):
                return {"data": [{"id": "b", "attributes": {"version": "7", "processingState": "VALID"}}]}
            return {"data": {"attributes": {"version": "9.8.7"}}}
        with patch.object(asc, "call", call), patch.object(asc, "version", lambda *_: {"id": "v", "attributes": {"versionString": "1.15.0"}}):
            with self.assertRaisesRegex(SystemExit, "9.8.7"):
                asc.cmd_attach("t", "a", 7)
        self.assertNotIn("PATCH", calls)


class AppInfoTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.object(asc.urllib.request, "urlopen",
                                      side_effect=AssertionError("offline test")))
        self.enterContext(contextlib.redirect_stdout(io.StringIO()))

    def test_developer_rejected_is_selected_regardless_of_response_order(self):
        for records in ([LIVE, REJECTED], [REJECTED, LIVE]):
            with self.subTest(records=records), patch.object(asc, "call", return_value={"data": records}):
                self.assertEqual(asc.app_info_id("test", "app"), "editable")

    def test_current_and_legacy_state_fields(self):
        for field in ("state", "appStoreState"):
            for state in ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED"):
                with self.subTest(field=field, state=state), patch.object(asc, "call", return_value={
                    "data": [LIVE, info("editable", **{field: state})]
                }):
                    self.assertEqual(asc.app_info_id("test", "app"), "editable")

    def test_prepare_for_submission_keeps_priority(self):
        with patch.object(asc, "call", return_value={"data": [
            REJECTED, info("draft", state="PREPARE_FOR_SUBMISSION")
        ]}):
            self.assertEqual(asc.app_info_id("test", "app"), "draft")

    def test_no_editable_info_fails_closed(self):
        cases = [[], [LIVE], [info("unknown")]]
        for state in ("WAITING_FOR_REVIEW", "IN_REVIEW", "PENDING_DEVELOPER_RELEASE",
                      "READY_FOR_DISTRIBUTION", "FUTURE_STATE"):
            # A present current state must not be overridden by a stale legacy field.
            cases.append([info("locked", state=state, appStoreState="PREPARE_FOR_SUBMISSION")])
        for records in cases:
            with self.subTest(records=records), patch.object(asc, "call", return_value={"data": records}):
                with self.assertRaisesRegex(SystemExit, "可编辑.*appInfo"):
                    asc.app_info_id("test", "app")

    def test_api_error_is_not_treated_as_an_editable_record(self):
        with patch.object(asc, "call", return_value={"ERROR": 503, "body": {"errors": []}}):
            with self.assertRaisesRegex(SystemExit, "HTTP 503"):
                asc.app_info_id("test", "app")

    def test_text_updates_or_creates_localization_on_editable_info(self):
        for exists in (True, False):
            def respond(tok, method, path, body=None):
                if path == "/apps/app/appStoreVersions?limit=10":
                    return {"data": [{"id": "version", "attributes": {"appStoreState": "DEVELOPER_REJECTED"}}]}
                if path == "/apps/app/appInfos":
                    return {"data": [LIVE, REJECTED]}
                if method == "GET":
                    self.assertEqual(path, "/appInfos/editable/appInfoLocalizations?limit=50")
                    return {"data": [{"id": "editable-en", "attributes": {"locale": "en-US"}}] if exists else []}
                return {}

            with self.subTest(exists=exists), patch.object(asc, "call", side_effect=respond) as call, \
                    patch.object(asc, "read_locale_dir", return_value={"en-US": {
                        "name.txt": "Example", "subtitle.txt": "Example subtitle",
                        "privacy_url.txt": "https://example.invalid/privacy",
                    }}):
                asc.cmd_text("test", "app")
                args = call.call_args.args
                self.assertEqual(args[1:3], ("PATCH", "/appInfoLocalizations/editable-en") if exists
                                 else ("POST", "/appInfoLocalizations"))
                data = args[3]["data"]
                if not exists:
                    self.assertEqual(data["relationships"]["appInfo"]["data"]["id"], "editable")
                self.assertEqual(data["attributes"]["name"], "Example")

    def test_rating_and_category_write_only_to_editable_info(self):
        for command, path in ((asc.cmd_rating, "/ageRatingDeclarations/editable"),
                              (asc.cmd_category, "/appInfos/editable")):
            with self.subTest(command=command.__name__), \
                    patch.object(asc, "call", side_effect=[{"data": [LIVE, REJECTED]}, {}]) as call, \
                    patch.object(asc.os.path, "exists", return_value=True), \
                    patch("builtins.open", mock_open(read_data="PRODUCTIVITY")):
                command("test", "app")
                self.assertEqual(call.call_args.args[1:3], ("PATCH", path))

    def test_all_app_info_writers_stop_before_any_write_when_live_only(self):
        for command in (asc.cmd_text, asc.cmd_category, asc.cmd_rating):
            with self.subTest(command=command.__name__), \
                    patch.object(asc, "version", return_value={"id": "version"}), \
                    patch.object(asc, "call", return_value={"data": [LIVE]}) as call:
                with self.assertRaises(SystemExit):
                    command("test", "app")
                self.assertEqual([c.args[1] for c in call.call_args_list], ["GET"])

    def test_status_can_still_read_live_only_app(self):
        def respond(tok, method, path, body=None):
            self.assertEqual(method, "GET")
            if path == "/apps/app":
                return {"data": {"attributes": {"name": "Example", "bundleId": "invalid.example.app"}}}
            if path == "/apps/app/appInfos":
                return {"data": [LIVE]}
            if path.endswith("ageRatingDeclaration"):
                return {"data": {"attributes": {}}}
            if "appStoreVersionLocalizations" in path:
                return {"data": []}
            return {"data": None}

        with patch.object(asc, "call", side_effect=respond), patch.object(asc, "version", return_value={
            "id": "live-version", "attributes": {"versionString": "1.0", "appStoreState": "READY_FOR_SALE"}
        }):
            asc.cmd_status("test", "app")


class ReviewNotesTests(unittest.TestCase):
    """The console can hold review notes and attachments that the repository does not (dev-board#1777)."""

    def setUp(self):
        self.enterContext(patch.object(asc.urllib.request, "urlopen",
                                      side_effect=AssertionError("offline test")))
        self.out = io.StringIO()
        self.enterContext(contextlib.redirect_stdout(self.out))

    def run_review(self, repo, old_notes, new_notes=None, old_files=(), new_files=()):
        sent = []

        def respond(tok, method, path, body=None):
            if method == "PATCH":
                sent.append(body["data"]["attributes"])
                return {}
            if path.startswith("/apps/app/appStoreVersions"):
                return {"data": [
                    {"id": "new", "attributes": {"appStoreState": "PREPARE_FOR_SUBMISSION", "versionString": "2"}},
                    {"id": "old", "attributes": {"appStoreState": "READY_FOR_SALE", "versionString": "1"}}]}
            which = "new" if "new" in path else "old"
            if path.endswith("/appStoreReviewAttachments"):
                return {"data": [{"attributes": {"fileName": f}} for f in (new_files if which == "new" else old_files)]}
            return {"data": {"id": "d-" + which, "attributes": {"notes": new_notes if which == "new" else old_notes}}}

        with patch.object(asc, "call", side_effect=respond), \
                patch.object(asc.os.path, "isdir", return_value=True), \
                patch.object(asc.os.path, "exists", side_effect=lambda p: p.endswith("notes.txt")), \
                patch("builtins.open", mock_open(read_data=repo)):
            try:
                asc.cmd_review("t", "app")
                stopped = None
            except SystemExit as e:
                stopped = str(e)
        return sent, stopped

    def test_console_only_paragraph_is_kept_and_new_repo_line_is_added_once(self):
        sent, stopped = self.run_review("Sign in.\n\nTap Turn on.", "Sign in.\n\nAssessment for 1.")
        self.assertIsNone(stopped)
        self.assertEqual(sent[0]["notes"], "Sign in.\n\nAssessment for 1.\n\nTap Turn on.")

    def test_second_run_changes_nothing(self):
        saved = "Sign in.\n\nAssessment for 1.\n\nTap Turn on."
        sent, _ = self.run_review("Sign in.\n\nTap Turn on.", "Sign in.", new_notes=saved)
        self.assertEqual(sent[0]["notes"], saved)

    def test_note_dropped_from_the_new_version_is_taken_from_the_previous_one(self):
        sent, _ = self.run_review("Sign in.", "Sign in.\n\nAssessment for 1.", new_notes="Sign in.")
        self.assertIn("Assessment for 1.", sent[0]["notes"])

    def test_missing_attachment_stops_the_job(self):
        _, stopped = self.run_review("Sign in.", "Sign in.", old_files=["report.pdf"])
        self.assertIn("report.pdf", stopped)

    def test_attachment_present_goes_on(self):
        _, stopped = self.run_review("Sign in.", "Sign in.", old_files=["report.pdf"], new_files=["report.pdf"])
        self.assertIsNone(stopped)

    def test_notes_over_the_limit_stop_before_writing(self):
        sent, stopped = self.run_review("x" * 3000, "y" * 3000)
        self.assertEqual(sent, [])
        self.assertIn("4000", stopped)

    def test_note_text_is_never_printed(self):
        self.run_review("Sign in.", "Sign in.\n\nsecret-line")
        self.assertNotIn("secret-line", self.out.getvalue())

if __name__ == "__main__":
    unittest.main()


def ver(identifier, version_string, state):
    return {"id": identifier, "attributes": {"versionString": version_string, "appStoreState": state}}


class WithdrawTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.object(asc.urllib.request, "urlopen",
                                      side_effect=AssertionError("offline test")))
        self.enterContext(contextlib.redirect_stdout(io.StringIO()))

    def run_withdraw(self, versions, expected="1.12.3", confirmed=True, after=None):
        """versions: list returned before the cancel; after: list returned once it is processed."""
        cancelled = []

        def respond(tok, method, path, body=None):
            if path.startswith("/apps/app/appStoreVersions"):
                return {"data": after if cancelled and after is not None else versions}
            if path.startswith("/apps/app/reviewSubmissions"):
                self.assertIn("IN_REVIEW", path)
                return {"data": [{"id": "sub"}]}
            if method == "PATCH":
                self.assertEqual(path, "/reviewSubmissions/sub")
                self.assertEqual(body["data"]["attributes"], {"canceled": True})
                cancelled.append(path)
                return {}
            self.fail(f"unexpected {method} {path}")

        with patch.object(asc, "call", side_effect=respond):
            asc.cmd_withdraw("tok", "app", expected, confirmed, wait=30, sleep=lambda s: None)
        return cancelled

    def test_cancels_matching_version_and_waits_until_editable(self):
        cancelled = self.run_withdraw([ver("v", "1.12.3", "IN_REVIEW")],
                                      after=[ver("v", "1.12.3", "DEVELOPER_REJECTED")])
        self.assertEqual(cancelled, ["/reviewSubmissions/sub"])

    def test_refuses_a_different_version_in_review(self):
        with self.assertRaisesRegex(SystemExit, "不是 1.12.3"):
            self.run_withdraw([ver("v", "1.12.4", "WAITING_FOR_REVIEW")])

    def test_dry_run_and_nothing_in_review_do_not_cancel(self):
        self.assertEqual(self.run_withdraw([ver("v", "1.12.3", "IN_REVIEW")], confirmed=False), [])
        self.assertEqual(self.run_withdraw([ver("v", "1.12.3", "READY_FOR_SALE")]), [])

    def test_setversion_defaults_to_auto_and_patches_only_release_type_in_review(self):
        patched = []

        def respond(tok, method, path, body=None):
            if method == "GET":
                v = ver("v", "1.13.0", "WAITING_FOR_REVIEW")
                v["attributes"]["releaseType"] = "MANUAL"
                return {"data": [v]}
            patched.append((path, body["data"]["attributes"]))
            return {}

        with patch.object(asc, "call", side_effect=respond), \
             patch.object(asc, "marketing_version", return_value="1.13.0"):
            asc.cmd_setversion("tok", "app")
        self.assertEqual(patched, [("/appStoreVersions/v", {"releaseType": "AFTER_APPROVAL"})])

    def test_stops_when_version_never_becomes_editable(self):
        with self.assertRaisesRegex(SystemExit, "仍是 IN_REVIEW"):
            self.run_withdraw([ver("v", "1.12.3", "IN_REVIEW")])
