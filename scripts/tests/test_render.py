from pathlib import Path
import runpy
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
