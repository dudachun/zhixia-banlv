import csv
import json
import tempfile
import unittest
from pathlib import Path

from voice_eval_batch import (
    build_payload,
    load_eval_cases,
    render_review_sheet,
    slugify_case_id,
    write_manifest,
)


class VoiceEvalBatchTests(unittest.TestCase):
    def test_load_eval_cases_reads_required_fields(self):
        cases = load_eval_cases("DevTools/ExpressiveTts/voice_eval_cases.json")

        self.assertGreaterEqual(len(cases), 20)
        self.assertEqual("comfort_tired_01", cases[0]["id"])
        self.assertIn("text", cases[0])
        self.assertIn("voiceStyle", cases[0])
        self.assertIn("emotionIntensity", cases[0])

    def test_build_payload_maps_case_to_unity_contract(self):
        payload = build_payload(
            {
                "id": "shy_miss_01",
                "text": "你这么问的话，我会有点不好意思。",
                "emotion": "shy",
                "emotionState": "Shy",
                "emotionIntensity": 0.82,
                "voiceStyle": "soft_breath",
                "motion": "shy_glance",
                "face": "blush_soft",
                "gaze": "look_at_user",
                "stylePrompt": "轻声、带一点害羞气息。",
            },
            voice="xiaolian_default",
        )

        self.assertEqual("你这么问的话，我会有点不好意思。", payload["text"])
        self.assertEqual("xiaolian_default", payload["voice"])
        self.assertEqual("soft_breath", payload["voiceStyle"])
        self.assertEqual("Shy", payload["emotionState"])
        self.assertEqual(0.82, payload["emotionIntensity"])

    def test_slugify_case_id_is_filesystem_safe(self):
        self.assertEqual("shy_miss_01", slugify_case_id("shy/miss 01"))
        self.assertEqual("case", slugify_case_id("   "))

    def test_manifest_and_review_sheet_are_written(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            output_dir = Path(temp_dir)
            records = [
                {
                    "id": "comfort_tired_01",
                    "text": "今天辛苦了。",
                    "voiceStyle": "soft_slow",
                    "emotionState": "Sad",
                    "wavPath": str(output_dir / "comfort.wav"),
                    "status": "ok",
                    "notes": "",
                }
            ]

            manifest_path = write_manifest(output_dir, records, endpoint="http://127.0.0.1:7860/tts")
            review_path = render_review_sheet(output_dir, records)

            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertEqual("http://127.0.0.1:7860/tts", manifest["endpoint"])
            self.assertEqual("comfort_tired_01", manifest["records"][0]["id"])

            with review_path.open("r", encoding="utf-8") as handle:
                rows = list(csv.DictReader(handle))
            self.assertEqual("comfort_tired_01", rows[0]["id"])
            self.assertIn("naturalness_1_5", rows[0])


if __name__ == "__main__":
    unittest.main()
