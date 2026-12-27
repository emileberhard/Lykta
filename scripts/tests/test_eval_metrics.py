import json
from pathlib import Path
import subprocess
import tempfile
import unittest


class EvalMetricsTests(unittest.TestCase):
    def test_widget_counts_toward_median_after_setup(self):
        with tempfile.TemporaryDirectory() as directory:
            for task, kind, seconds in [("water", "widget", 6), ("train", "activity", 10)]:
                trial = Path(directory) / task
                (trial / "artifacts").mkdir(parents=True)
                (trial / "result.json").write_text(json.dumps({
                    "task_name": task, "config": {"agent": {"name": "agent", "model_name": "model"}}, "agent_info": {},
                    "agent_execution": {"started_at": "2026-01-01T00:00:00Z"},
                }))
                (trial / "artifacts/events.json").write_text(json.dumps({"events": [
                    {"at": "2026-01-01T00:00:01Z", "name": "activity.put", "detail": {"name": "hello"}},
                    {"at": f"2026-01-01T00:00:{seconds:02d}Z", "name": f"{kind}.put", "detail": {}},
                ]}))
            script = Path(__file__).resolve().parents[1] / "eval-metrics"
            group, = json.loads(subprocess.check_output([script, "--json", directory]))
        self.assertEqual(group["median"]["accepted"], 8)
