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
