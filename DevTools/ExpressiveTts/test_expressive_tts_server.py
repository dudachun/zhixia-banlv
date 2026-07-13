import json
import io
import math
import struct
from argparse import Namespace
import threading
import unittest
import urllib.request
import wave
from http.server import ThreadingHTTPServer
from unittest import mock

from aicompanion_expressive_tts_server import (
    ExpressiveTtsHandler,
    MacOsSayEngine,
    MiniMaxWebSocketEngine,
    MockWavEngine,
    ServerConfig,
    TtsRequest,
    apply_wav_gain_db,
    build_minimax_speech_text,
    build_engine,
    finalize_wav_lengths,
    is_wav_bytes,
    normalize_tts_request,
    parse_args,
)


class ExpressiveTtsServerTests(unittest.TestCase):
    def test_normalize_request_keeps_unity_turn_plan_fields(self):
        request = normalize_tts_request(
            {
                "text": "靠近一点，我想认真听你说。",
                "voice": "xiaolian_default",
                "emotion": "shy",
                "emotionState": "Shy",
                "emotionIntensity": 0.83,
                "voiceStyle": "soft_breath",
                "stylePrompt": "轻声、带一点害羞气息。",
                "speed": 0.91,
                "volume": 1,
                "motion": "shy_glance",
                "face": "blush_soft",
                "gaze": "look_at_user",
            },
            default_voice="fallback_voice",
        )

        self.assertEqual("靠近一点，我想认真听你说。", request.text)
        self.assertEqual("fallback_voice", request.voice)
        self.assertEqual("Shy", request.emotion_state)
        self.assertEqual(0.83, request.emotion_intensity)
        self.assertEqual("soft_breath", request.voice_style)
        self.assertEqual("shy_glance", request.motion)
        self.assertEqual("blush_soft", request.face)
        self.assertEqual("look_at_user", request.gaze)
        self.assertEqual("轻声、带一点害羞气息。", request.style_prompt)
        self.assertAlmostEqual(0.91, request.speed)

    def test_normalize_request_allows_boosted_volume(self):
        request = normalize_tts_request(
            {
                "text": "我在这里，声音会清楚一点。",
                "volume": 12,
                "outputGainDecibels": 10,
            },
            default_voice="xiaolian_default",
        )

        self.assertEqual(12.0, request.volume)
        self.assertEqual(10.0, request.output_gain_decibels)

    def test_apply_wav_gain_db_boosts_pcm_samples(self):
        source_wav = self._make_wav([1000, -1000, 0], sample_rate=8000)

        boosted_wav = apply_wav_gain_db(source_wav, 10.0)
        samples = self._read_wav_samples(boosted_wav)

        gain = math.pow(10.0, 10.0 / 20.0)
        self.assertEqual(round(1000 * gain), samples[0])
        self.assertEqual(round(-1000 * gain), samples[1])
        self.assertEqual(0, samples[2])

    def test_normalize_request_defaults_style_from_emotion(self):
        request = normalize_tts_request(
            {
                "text": "今天真的辛苦了。",
                "emotionState": "Sad",
                "emotionIntensity": 2.5,
            },
            default_voice="xiaolian_default",
        )

        self.assertEqual("xiaolian_default", request.voice)
        self.assertEqual("soft_slow", request.voice_style)
        self.assertEqual(1.0, request.emotion_intensity)
        self.assertIn("轻柔", request.style_prompt)

    def test_normalize_request_preserves_provider_voice_id(self):
        request = normalize_tts_request(
            {
                "text": "我在。",
                "voice": "Chinese (Mandarin)_Sweet_Lady",
            },
            default_voice="Chinese (Mandarin)_Warm_Girl",
        )

        self.assertEqual("Chinese (Mandarin)_Sweet_Lady", request.voice)

    def test_normalize_request_rejects_empty_text(self):
        with self.assertRaises(ValueError):
            normalize_tts_request({"text": "   "}, default_voice="xiaolian_default")

    def test_mock_engine_returns_wav_bytes_for_unity(self):
        request = TtsRequest(
            text="别急，我在这里。",
            voice="xiaolian_default",
            emotion="comforting",
            emotion_state="Spoiled",
            emotion_intensity=0.78,
            voice_style="soft_slow",
            style_prompt="语气轻柔、稍慢。",
            speed=0.88,
            volume=1.0,
            output_gain_decibels=0.0,
            motion="lean_in_soft",
            face="worried_soft",
            gaze="look_at_user",
            raw_payload={},
        )

        wav = MockWavEngine(sample_rate=16000).synthesize(request)

        self.assertTrue(is_wav_bytes(wav))
        self.assertGreater(len(wav), 44)
        self.assertIn(b"WAVE", wav[:16])

    def test_finalize_wav_lengths_rewrites_streaming_unknown_sizes(self):
        pcm = b"\x00\x01\x02\x03"
        wav = (
            b"RIFF"
            + (0xFFFFFFFF).to_bytes(4, "little")
            + b"WAVE"
            + b"fmt "
            + (16).to_bytes(4, "little")
            + b"\x01\x00\x01\x00\x80>\x00\x00\x00}\x00\x00\x02\x00\x10\x00"
            + b"data"
            + (0xFFFFFFFF).to_bytes(4, "little")
            + pcm
        )

        fixed = finalize_wav_lengths(wav)

        self.assertTrue(is_wav_bytes(fixed))
        self.assertEqual(len(fixed) - 8, int.from_bytes(fixed[4:8], "little"))
        data_index = fixed.index(b"data")
        self.assertEqual(len(pcm), int.from_bytes(fixed[data_index + 4 : data_index + 8], "little"))

    def test_request_can_roundtrip_json_shape(self):
        request = normalize_tts_request(
            json.loads(
                """
                {
                  "text": "你会不会想我？",
                  "voice": "xiaolian_default",
                  "emotionState": "Shy",
                  "voiceStyle": "sweet_close"
                }
                """
            ),
            default_voice="fallback_voice",
        )

        self.assertEqual("你会不会想我？", request.text)
        self.assertEqual("sweet_close", request.voice_style)

    def test_http_server_health_and_tts_endpoints(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), ExpressiveTtsHandler)
        server.tts_config = ServerConfig(  # type: ignore[attr-defined]
            engine=MockWavEngine(sample_rate=8000),
            default_voice="xiaolian_default",
        )
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()

        try:
            base_url = f"http://127.0.0.1:{server.server_address[1]}"
            with urllib.request.urlopen(f"{base_url}/health", timeout=5) as response:
                health = json.loads(response.read().decode("utf-8"))
            self.assertTrue(health["ok"])
            self.assertEqual("mock", health["engine"])
            self.assertEqual("/warmup", health["warmup_path"])

            with urllib.request.urlopen(f"{base_url}/warmup", timeout=5) as response:
                warmup = json.loads(response.read().decode("utf-8"))
            self.assertTrue(warmup["ok"])
            self.assertEqual("mock", warmup["engine"])
            self.assertFalse(warmup["warmed"])

            body = json.dumps(
                {
                    "text": "我在这里，慢慢说。",
                    "emotionState": "Spoiled",
                    "voiceStyle": "soft_slow",
                },
                ensure_ascii=False,
            ).encode("utf-8")
            request = urllib.request.Request(
                f"{base_url}/tts",
                data=body,
                method="POST",
                headers={"Content-Type": "application/json; charset=utf-8"},
            )
            with urllib.request.urlopen(request, timeout=5) as response:
                wav = response.read()

            self.assertEqual("audio/wav", response.headers["Content-Type"])
            self.assertTrue(is_wav_bytes(wav))
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)

    def test_parse_args_accepts_persistent_cosyvoice_engine(self):
        args = parse_args(
            [
                "--engine",
                "cosyvoice",
                "--port",
                "7861",
                "--cosyvoice-repo",
                "/tmp/CosyVoice",
                "--cosyvoice-model-dir",
                "/tmp/CosyVoice/pretrained_models/Fun-CosyVoice3-0.5B",
                "--prompt-wav",
                "/tmp/heroine.wav",
                "--prompt-text",
                "别急，我在这里。",
            ]
        )

        self.assertEqual("cosyvoice", args.engine)
        self.assertEqual(7861, args.port)
        self.assertEqual("/tmp/CosyVoice", args.cosyvoice_repo)
        self.assertEqual("/tmp/heroine.wav", args.prompt_wav)

    def test_build_engine_keeps_mock_lightweight(self):
        engine = build_engine(
            Namespace(
                engine="mock",
                sample_rate=16000,
                upstream="",
                macos_voice="",
                timeout=120,
                command="",
                cosyvoice_repo="",
                cosyvoice_model_dir="",
                cosyvoice_mode="auto",
                prompt_wav="",
                prompt_text="",
                speaker="",
            )
        )

        self.assertIsInstance(engine, MockWavEngine)

    def test_parse_args_accepts_low_latency_macos_say_engine(self):
        args = parse_args(["--engine", "macos_say", "--port", "7862", "--macos-voice", "Tingting"])

        self.assertEqual("macos_say", args.engine)
        self.assertEqual(7862, args.port)
        self.assertEqual("Tingting", args.macos_voice)

    def test_build_engine_can_create_low_latency_macos_say_engine(self):
        engine = build_engine(
            Namespace(
                engine="macos_say",
                sample_rate=16000,
                upstream="",
                macos_voice="Tingting",
                timeout=30,
                command="",
                cosyvoice_repo="",
                cosyvoice_model_dir="",
                cosyvoice_mode="auto",
                prompt_wav="",
                prompt_text="",
                speaker="",
            )
        )

        self.assertIsInstance(engine, MacOsSayEngine)

    def test_parse_args_accepts_minimax_engine_defaults(self):
        args = parse_args(["--engine", "minimax", "--port", "7863", "--default-voice", "Chinese (Mandarin)_Sweet_Lady"])

        self.assertEqual("minimax", args.engine)
        self.assertEqual(7863, args.port)
        self.assertEqual("wss://api.minimaxi.com/ws/v1/t2a_v2", args.minimax_endpoint)
        self.assertEqual("speech-2.8-hd", args.minimax_model)
        self.assertEqual("wav", args.minimax_format)
        self.assertEqual("Chinese (Mandarin)_Sweet_Lady", args.default_voice)

    def test_build_engine_can_create_minimax_engine_without_connecting(self):
        engine = build_engine(
            Namespace(
                engine="minimax",
                sample_rate=16000,
                upstream="",
                macos_voice="",
                timeout=30,
                command="",
                cosyvoice_repo="",
                cosyvoice_model_dir="",
                cosyvoice_mode="auto",
                prompt_wav="",
                prompt_text="",
                speaker="",
                default_voice="Chinese (Mandarin)_Sweet_Lady",
                minimax_api_key_env="MINIMAX_TEST_API_KEY",
                minimax_endpoint="wss://api.minimaxi.com/ws/v1/t2a_v2",
                minimax_model="speech-2.8-hd",
                minimax_format="wav",
                minimax_sample_rate=32000,
                minimax_bitrate=128000,
            )
        )

        self.assertIsInstance(engine, MiniMaxWebSocketEngine)
        self.assertEqual("Chinese (Mandarin)_Sweet_Lady", engine.default_voice)
        self.assertEqual("speech-2.8-hd", engine.model)

    def test_minimax_warmup_opens_connection_without_synthesizing_audio(self):
        engine = MiniMaxWebSocketEngine(
            api_key="test-key",
            endpoint="wss://api.minimaxi.com/ws/v1/t2a_v2",
            model="speech-2.8-hd",
            default_voice="Chinese (Mandarin)_Sweet_Lady",
        )

        with mock.patch.object(engine, "_ensure_connection") as ensure_connection:
            warmup = engine.warmup("Chinese (Mandarin)_Sweet_Lady")

        self.assertTrue(warmup["warmed"])
        self.assertEqual("speech-2.8-hd", warmup["model"])
        ensure_connection.assert_called_once()
        request = ensure_connection.call_args.args[0]
        self.assertEqual("嗯。", request.text)
        self.assertEqual("Chinese (Mandarin)_Sweet_Lady", request.voice)

    def test_minimax_speech_text_adds_private_vocal_cues(self):
        request = normalize_tts_request(
            {
                "text": "别急，我在。你这句话让我有点心疼。",
                "emotionState": "Sad",
                "emotionIntensity": 0.91,
                "voiceStyle": "tearful_soft",
            },
            default_voice="xiaolian_default",
        )

        speech_text = build_minimax_speech_text(request)

        self.assertIn("(sighs)", speech_text)
        self.assertIn("别急，我在。", speech_text)
        self.assertNotEqual(request.text, speech_text)

    def _make_wav(self, samples, sample_rate):
        output = io.BytesIO()
        with wave.open(output, "wb") as wav_file:
            wav_file.setnchannels(1)
            wav_file.setsampwidth(2)
            wav_file.setframerate(sample_rate)
            wav_file.writeframes(b"".join(struct.pack("<h", sample) for sample in samples))
        return output.getvalue()

    def _read_wav_samples(self, data):
        with wave.open(io.BytesIO(data), "rb") as wav_file:
            frames = wav_file.readframes(wav_file.getnframes())
        return [sample[0] for sample in struct.iter_unpack("<h", frames)]


if __name__ == "__main__":
    unittest.main()
