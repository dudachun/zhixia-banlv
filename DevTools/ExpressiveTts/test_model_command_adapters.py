import tempfile
import unittest
import wave
from pathlib import Path

from cosyvoice_infer import build_cosyvoice_instruction, resolve_cosyvoice_mode, resolve_speed, write_pcm16_wav
from indextts2_infer import build_indextts2_infer_options, resolve_emotion_vector


class ModelCommandAdapterTests(unittest.TestCase):
    def test_cosyvoice_instruction_contains_style_and_emotion(self):
        instruction = build_cosyvoice_instruction(
            {
                "stylePrompt": "轻声、带一点害羞气息。",
                "voiceStyle": "soft_breath",
                "emotionState": "Shy",
            }
        )

        self.assertIn("轻声、带一点害羞气息。", instruction)
        self.assertIn("Shy", instruction)
        self.assertIn("soft_breath", instruction)
        self.assertTrue(instruction.endswith("<|endofprompt|>"))

    def test_cosyvoice_auto_mode_prefers_instruct2_when_prompt_wav_exists(self):
        self.assertEqual("instruct2", resolve_cosyvoice_mode({"promptWav": "heroine.wav"}, "auto"))
        self.assertEqual("instruct", resolve_cosyvoice_mode({}, "auto", "pretrained_models/CosyVoice-300M-Instruct"))
        self.assertEqual("sft", resolve_cosyvoice_mode({}, "auto"))
        self.assertEqual("zero_shot", resolve_cosyvoice_mode({}, "zero_shot"))

    def test_cosyvoice_auto_mode_detects_cosyvoice3(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            Path(temp_dir, "cosyvoice3.yaml").write_text("sample_rate: 24000\n", encoding="utf-8")

            self.assertEqual("instruct2", resolve_cosyvoice_mode({}, "auto", temp_dir))

    def test_cosyvoice_speed_is_clamped(self):
        self.assertEqual(1.0, resolve_speed({}))
        self.assertEqual(0.5, resolve_speed({"speed": 0.1}))
        self.assertEqual(1.5, resolve_speed({"speed": 2.0}))
        self.assertEqual(0.88, resolve_speed({"speed": "0.88"}))

    def test_cosyvoice_writes_unity_safe_pcm16_wav(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            output_path = Path(temp_dir, "output.wav")

            write_pcm16_wav(str(output_path), [0.0, 0.5, -0.5], 24000)

            with wave.open(str(output_path), "rb") as wav_file:
                self.assertEqual(1, wav_file.getnchannels())
                self.assertEqual(2, wav_file.getsampwidth())
                self.assertEqual(24000, wav_file.getframerate())
                self.assertEqual(3, wav_file.getnframes())

    def test_indextts2_builds_text_emotion_options(self):
        options = build_indextts2_infer_options(
            {
                "text": "你会不会想我？",
                "voiceStyle": "sweet_close",
                "stylePrompt": "亲密、甜一点，距离感近。",
                "emotionIntensity": 0.8,
            },
            "heroine.wav",
        )

        self.assertEqual("heroine.wav", options["spk_audio_prompt"])
        self.assertTrue(options["use_emo_text"])
        self.assertEqual("亲密、甜一点，距离感近。", options["emo_text"])
        self.assertAlmostEqual(0.63, options["emo_alpha"])

    def test_indextts2_emotion_vector_matches_voice_style(self):
        vector = resolve_emotion_vector({"voiceStyle": "low_short", "emotionIntensity": 1.0})

        self.assertEqual(8, len(vector))
        self.assertGreater(vector[1], vector[0])
        self.assertGreater(vector[1], vector[2])


if __name__ == "__main__":
    unittest.main()
