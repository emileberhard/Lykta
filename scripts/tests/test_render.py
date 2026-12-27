import os
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import Mock, patch


class RenderTests(unittest.TestCase):
    def test_blocked_previews_share_one_deadline(self):
        renderer = runpy.run_path(str(Path(__file__).resolve().parents[1] / "render"))
        error = renderer["RenderError"]
        xcode = Mock()
        xcode.call.side_effect = error("PreviewBlockedReason")
        with patch("time.monotonic", side_effect=[0, 0, 350, 361]), patch("time.sleep"):
            with self.assertRaisesRegex(error, "within 360 seconds"):
                renderer["render"](xcode, "workspace", 0, "lock", False, Path("preview.png"))
        self.assertEqual([call.kwargs["timeout"] for call in xcode.call.call_args_list], [360, 10])

    def test_edit_during_build_cannot_poison_the_original_source_key(self):
        renderer = runpy.run_path(str(Path(__file__).resolve().parents[1] / "render"))
        build = renderer["engine_app"]
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            product = root / "Build/Products/Debug-maccatalyst/LyktaRender.app"
            product.mkdir(parents=True)
            source = root / "View.swift"
            source.write_text("before")

            def command(*args, **kwargs):
                if args[0] == "git":
                    return "View.swift"
                if args[1] == "-version":
                    return "toolchain"
                source.write_text("after")

            apps = root / "apps"
            (root / ".local").mkdir()
            with patch.dict(build.__globals__, ROOT=root, BUILD=root, APPS=apps, run=command):
                with self.assertRaisesRegex(renderer["RenderError"], "changed"):
                    build()
                self.assertFalse(any(path.is_dir() for path in apps.iterdir()))

    def test_build_sees_same_size_backdated_edits_and_local_settings(self):
        renderer = runpy.run_path(str(Path(__file__).resolve().parents[1] / "render"))
        build = renderer["engine_app"]
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            product = root / "Build/Products/Debug-maccatalyst/LyktaRender.app"
            product.mkdir(parents=True)
            source = root / "iOS/Rendering/View.swift"
            source.parent.mkdir(parents=True)
            settings = root / "iOS/Config/Local.xcconfig"
            settings.parent.mkdir()
            (root / ".local").mkdir()
            seen = []

            def command(*args, **kwargs):
                if args[0] == "git":
                    return "iOS/Rendering/View.swift"
                if args[1] == "-version":
                    return "toolchain"
                project = Path(args[args.index("-project") + 1]).parent
                view = project / "Rendering/View.swift"
                if not seen:
                    os.utime(view, (1, 1))
                seen.append((view.read_text(), view.stat().st_mtime_ns, (project / "Config/Local.xcconfig").exists()))

            with patch.dict(build.__globals__, ROOT=root, BUILD=root, APPS=root / "apps", run=command):
                for value in ("one", "two"):
                    source.write_text(value)
                    os.utime(source, (1, 1))
                    build()
                settings.write_text("SWIFT_ACTIVE_COMPILATION_CONDITIONS = TEST")
                build()
                settings.unlink()
                build()
            self.assertEqual([(value, configured) for value, _, configured in seen], [("one", False), ("two", False), ("two", True)])
            self.assertNotEqual(seen[0][1], seen[1][1])
            self.assertEqual(seen[1][1], seen[2][1])

    def test_preview_fails_if_xcode_did_not_consume_the_input_and_releases_only_its_simulator(self):
        renderer = runpy.run_path(str(Path(__file__).resolve().parents[1] / "render"))
        capture = renderer["xcode_renders"]
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            stage = root / ".local/render"
            stage.mkdir(parents=True)
            xcode = Mock()
            commands = Mock()
            devices = Mock(side_effect=[{"existing"}, {"existing", "mine", "concurrent"}])

            def call(tool, arguments, **options):
                if tool == "XcodeOpenWorkspace":
                    return {"workspaceIdentifier": "test"}
                if tool == "XcodeListRunDestinations":
                    return {"destinations": [{"isActive": True, "isSimulator": True, "displayTitle": "iPhone"}]}
                if tool == "BuildProject":
                    return {"errors": []}
                if tool == "RenderPreview":
                    (stage / "existing.simulator").touch()
                    (stage / "mine.simulator").touch()
                    image = root / "stale.png"
                    image.write_bytes(b"old")
                    return {"snapshot": {"path": str(image)}}

            xcode.call.side_effect = call
            with patch.dict(capture.__globals__, STAGE=stage, XCODE_ROOT=root, Xcode=lambda: xcode,
                            preview_devices=devices, run=commands, saved_sources=lambda inputs: {}):
                with self.assertRaisesRegex(renderer["RenderError"], "did not read"):
                    capture([("sample", "activity", {"layout": {"lockScreen": "new"}})], ["lock"], False, root)
            self.assertFalse((root / "sample-lock.png").exists())
            commands.assert_called_once_with("xcrun", "simctl", "--set", "previews", "shutdown", "mine", timeout=30)
            self.assertEqual(xcode.call.call_args.args[0], "XcodeCloseWorkspace")
            xcode.close.assert_called_once()
