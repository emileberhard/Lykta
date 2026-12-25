import importlib.machinery
import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

loader = importlib.machinery.SourceFileLoader("app_store_connect", str(Path(__file__).resolve().parents[1] / "app-store-connect"))
spec = importlib.util.spec_from_loader(loader.name, loader)
asc = importlib.util.module_from_spec(spec)
loader.exec_module(asc)


class ScreenshotProcessingTests(unittest.TestCase):
    def test_ready_placements_need_no_further_processing(self):
        for state in ("ACTIVE", "PARENT_PREPARE_FOR_SUBMISSION", "PARENT_READY_FOR_REVIEW",
                      "PARENT_WAITING_FOR_REVIEW", "PARENT_IN_REVIEW", "PARENT_APPROVED"):
            with self.subTest(state=state), patch.object(asc, "api", return_value={"attributes": {"state": state}}), \
                 patch.object(asc.time, "sleep", side_effect=AssertionError("A ready placement must not wait")):
                asc.wait_for_screenshots(["screenshot"])

    def test_unknown_and_processing_states_wait_until_the_deadline(self):
        for state in ("ASSET_PROCESSING", "PENDING", "UPLOAD_COMPLETE", "PARENT_FUTURE_STATE"):
            with self.subTest(state=state), patch.object(asc, "api", return_value={"attributes": {"state": state}}), \
                 patch.object(asc, "DEADLINE", 1), patch.object(asc.time, "monotonic", return_value=2):
                with self.assertRaisesRegex(SystemExit, f"40 minutes.*screenshot.*{state}"):
                    asc.wait_for_screenshots(["screenshot"])

    def test_pending_placements_are_polled_until_every_screenshot_is_ready(self):
        states = {"appAssetLibraryPlacements/ipad": ["ACTIVE"], "appAssetLibraryPlacements/iphone": ["PENDING", "ACTIVE"]}

        def placement(method, path):
            remaining = states[path]
            return {"attributes": {"state": remaining.pop(0) if remaining else "ACTIVE"}}

        with patch.object(asc, "api", side_effect=placement), patch.object(asc.time, "sleep") as sleep:
            asc.wait_for_screenshots(["ipad", "iphone"])
            self.assertFalse(any(states.values()))
            sleep.assert_called()

    def test_failed_processing_reports_the_apple_failure(self):
        with patch.object(asc, "api", return_value={"attributes": {"state": "FAILED", "stateDetails": "Invalid image"}}):
            with self.assertRaisesRegex(SystemExit, "Invalid image"):
                asc.wait_for_screenshots(["screenshot"])


class BuildIdentityTests(unittest.TestCase):
    def test_pending_uploads_count_toward_the_next_global_build(self):
        with patch.object(asc, "api", side_effect=[
            [{"attributes": {"version": "10"}}],
            [{"attributes": {"cfBundleVersion": "12"}}],
        ]):
            self.assertEqual(13, asc.next_build_number("app"))

    def test_acceptance_filters_the_exact_uploaded_build(self):
        with patch.object(asc, "api", return_value=[]) as api:
            self.assertIsNone(asc.processed_build("app", "1.3.2", "11"))
            self.assertEqual("11", api.call_args_list[0].kwargs["filter[version]"])
            self.assertEqual("1.3.2", api.call_args_list[0].kwargs["filter[preReleaseVersion.version]"])

    def test_rejected_upload_reports_the_exact_builds_errors(self):
        with patch.object(asc, "api", side_effect=[[], [{"attributes": {"state": {
            "state": "FAILED", "errors": [{"code": "ITMS-90626", "description": "Missing entitlement"}]
        }}}]]) as api:
            with self.assertRaisesRegex(SystemExit, r"1\.3\.2 \(11\).*ITMS-90626 Missing entitlement"):
                asc.processed_build("app", "1.3.2", "11")
            self.assertEqual("11", api.call_args.kwargs["filter[cfBundleVersion]"])


def submission(identifier, version, state):
    return {"id": identifier, "attributes": {"state": state},
            "relationships": {"appStoreVersionForReview": {"data": version and {"type": "appStoreVersions", "id": version}}}}


def item(identifier, version, state):
    return {"id": identifier, "attributes": {"state": state},
            "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": version}}}}


class ReviewPolicyTests(unittest.TestCase):
    def test_a_rerun_leaves_its_own_version_in_review(self):
        with patch.object(asc, "api", return_value=[{"id": "review", "attributes": {
            "appVersionState": "WAITING_FOR_REVIEW", "versionString": "0.14.3"
        }}]) as api:
            self.assertEqual((None, False), asc.draft_version("app", "0.14.3", "build"))
            self.assertEqual(["GET"], [call.args[0] for call in api.call_args_list])

    def test_a_rerun_resumes_its_prepared_draft_without_touching_locked_screenshots(self):
        def api(method, path, data=None, **params):
            if path == "apps/app/appStoreVersions":
                return [{"id": "draft", "attributes": {"appVersionState": "READY_FOR_REVIEW", "versionString": "0.14.3"}}]
            if path == "appStoreVersions/draft/build":
                return {"id": "build"}

        with patch.object(asc, "api", side_effect=api) as recorded:
            self.assertEqual(("draft", True), asc.draft_version("app", "0.14.3", "build"))
        self.assertEqual(["GET", "GET"], [call.args[0] for call in recorded.call_args_list])

    def test_a_newer_tag_leaves_an_older_version_in_review_in_the_queue(self):
        for state in ("WAITING_FOR_REVIEW", "IN_REVIEW"):
            with patch.object(asc, "api", return_value=[{"id": "review", "attributes": {
                "appVersionState": state, "versionString": "0.10.0"
            }}]) as api:
                self.assertEqual((None, False), asc.draft_version("app", "0.14.3", "build"))
                self.assertEqual(["GET"], [call.args[0] for call in api.call_args_list])

    def test_a_newer_tag_deletes_its_versions_item_from_an_unsubmitted_draft(self):
        writes = []

        def api(method, path, data=None, **params):
            if method != "GET":
                writes.append((method, path))
            if path == "reviewSubmissions":
                return [submission("draft", "review", "READY_FOR_REVIEW")]
            if path == "reviewSubmissions/draft/items":
                return [item("event", "other", "READY_FOR_REVIEW"), item("ours", "review", "READY_FOR_REVIEW")]
            if path == "appStoreVersions/review":
                return {"attributes": {"appVersionState": "PREPARE_FOR_SUBMISSION"}}

        with patch.object(asc, "api", side_effect=api):
            asc.withdraw("app", "review", "0.10.0")
        self.assertEqual([("DELETE", "reviewSubmissionItems/ours")], writes)

    def test_a_rejected_version_resolves_its_own_item_in_its_own_submission(self):
        writes = []

        def api(method, path, data=None, **params):
            if method != "GET":
                writes.append((method, path, data))
            if path == "reviewSubmissions":
                return [submission("event", None, "UNRESOLVED_ISSUES"), submission("rejected", "version", "UNRESOLVED_ISSUES")]
            if path == "reviewSubmissions/rejected/items":
                return [item("other", "event-version", "REJECTED"), item("ours", "version", "REJECTED")]

        with patch.object(asc, "api", side_effect=api):
            asc.submit_for_review("app", "version", "0.14.3")
        self.assertEqual([
            ("PATCH", "reviewSubmissionItems/ours", {"type": "reviewSubmissionItems", "id": "ours", "attributes": {"resolved": True}}),
            ("PATCH", "reviewSubmissions/rejected", {"type": "reviewSubmissions", "id": "rejected", "attributes": {"submitted": True}}),
        ], writes)

    def test_a_new_submission_carries_the_version(self):
        writes = []

        def api(method, path, data=None, **params):
            if method != "GET":
                writes.append((method, path, data))
            if path == "reviewSubmissions" and method == "POST":
                return {"id": "new"}
            if method == "GET":
                return []

        with patch.object(asc, "api", side_effect=api):
            asc.submit_for_review("app", "version", "0.14.3")
        self.assertEqual([("POST", "reviewSubmissions"), ("POST", "reviewSubmissionItems"), ("PATCH", "reviewSubmissions/new")],
                         [(method, path) for method, path, _ in writes])
        self.assertEqual({"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": "new"}},
                          "appStoreVersion": {"data": {"type": "appStoreVersions", "id": "version"}}}, writes[1][2]["relationships"])
        self.assertEqual({"submitted": True}, writes[2][2]["attributes"])

    def test_a_failed_build_changes_nothing_in_app_store_connect(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "01.png").write_bytes(b"fixture image")
            with patch.object(asc, "api", return_value=[{"attributes": {"processingState": "INVALID"}}]) as api:
                with self.assertRaisesRegex(SystemExit, "INVALID"):
                    asc.app_store("app", "0.14.3", "11", root, "notes")
                self.assertTrue(all(call.args[0] == "GET" for call in api.call_args_list))

    def test_without_external_groups_no_beta_review_is_submitted(self):
        with patch.object(asc, "api", side_effect=[[{"id": "english"}], None, []]) as api:
            asc.submit_beta("app", "1.3.2", "build", "notes")
            groups = next(call for call in api.call_args_list if call.args == ("GET", "betaGroups"))
            self.assertEqual("false", groups.kwargs["filter[isInternalGroup]"])
            self.assertFalse(any(call.args[0] == "POST" for call in api.call_args_list))


class UploadFenceTests(unittest.TestCase):
    def test_a_first_attempt_uses_the_higher_of_the_reserved_and_next_global_number(self):
        for number, expected in ((12, 13), (14, 14)):
            with self.subTest(number=number), patch.object(asc, "next_build_number", return_value=number), \
                 patch.object(asc, "uploaded_build_numbers") as existing, patch.object(asc.time, "sleep") as sleep:
                self.assertEqual((expected, False), asc.reserve_build("app", "1.3.2", "13", fenced=False))
                existing.assert_not_called()
                sleep.assert_not_called()

    def test_a_fenced_rerun_waits_for_the_build_and_never_reserves_a_second_number(self):
        with patch.object(asc, "uploaded_build_numbers", side_effect=[[], [], ["12"]]), patch.object(asc, "next_build_number") as reserve, \
             patch.object(asc.time, "sleep"):
            self.assertEqual((12, True), asc.reserve_build("app", "1.3.2", "12", fenced=True))
            reserve.assert_not_called()

    def test_a_fenced_rerun_times_out_without_a_build_at_or_above_its_reservation(self):
        for uploads in ([], ["1"]):
            with self.subTest(uploads=uploads), patch.object(asc, "uploaded_build_numbers", return_value=uploads), \
                 patch.object(asc, "next_build_number") as reserve, patch.object(asc.time, "sleep"), \
                 patch.object(asc.time, "monotonic", side_effect=[0, 1, 901]):
                with self.assertRaisesRegex(SystemExit, "do not upload again"):
                    asc.reserve_build("app", "1.3.2", "12", fenced=True)
                reserve.assert_not_called()


class UploadCleanupTests(unittest.TestCase):
    def test_cleanup_keeps_placed_images_and_only_deletes_owned_images(self):
        requests = []

        def api(method, path, **params):
            requests.append((method, path))
            if method == "GET":
                return {"relationships": {"placements": {"data": [{"id": "placement"}] if path.endswith("placed") else []}}}

        with patch.object(asc, "api", side_effect=api):
            asc.delete_unplaced(["placed", "reserved"])
        self.assertEqual([("DELETE", "appAssetLibraryImages/reserved")], [request for request in requests if request[0] == "DELETE"])
        self.assertTrue(all(path.startswith("appAssetLibraryImages/") for _, path in requests))

    def test_a_failed_transfer_reclaims_its_reserved_image(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "01.png").write_bytes(b"fixture image")
            reservation = {"id": "reserved", "attributes": {"uploadOperations": [
                {"url": "https://example.com/upload", "offset": 0, "length": 13, "method": "PUT", "requestHeaders": []}
            ]}}
            with patch.object(asc, "processed_build", return_value="build"), \
                 patch.object(asc, "draft_version", return_value=("version", False)), \
                 patch.object(asc, "api", side_effect=[{"id": "library"}, reservation]), \
                 patch.object(asc, "send", side_effect=asc.RequestFailed("transfer failed")), \
                 patch.object(asc, "delete_unplaced") as cleanup:
                with self.assertRaisesRegex(asc.RequestFailed, "transfer failed"):
                    asc.app_store("app", "1.3.2", "11", root, "notes")
                cleanup.assert_called_once_with(["reserved"])
