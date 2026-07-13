#!/usr/bin/env python3
"""Local expressive TTS adapter for AI Companion.

The app sends the stable CompanionTurnPlan voice payload to this service. The
service can return a diagnostic WAV locally, forward the request to another
HTTP TTS server, or run a trusted local command that writes WAV output.
"""

import argparse
import base64
import hashlib
import io
import json
import math
import os
import secrets
import shlex
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import wave
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from socketserver import ThreadingMixIn
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import urlparse


DEFAULT_HOST = "0.0.0.0"
DEFAULT_PORT = 7860
DEFAULT_VOICE = "xiaolian_default"
# China mainland MiniMax accounts should use api.minimaxi.com. Do not switch this
# to the international api.minimax.io endpoint based on the current network IP.
DEFAULT_MINIMAX_ENDPOINT = "wss://api.minimaxi.com/ws/v1/t2a_v2"
DEFAULT_MINIMAX_MODEL = "speech-2.8-hd"
DEFAULT_MINIMAX_VOICE = "Chinese (Mandarin)_Sweet_Lady"
MAX_REQUEST_BYTES = 256 * 1024
MAX_SYNTHESIS_VOLUME = 12.0
MAX_OUTPUT_GAIN_DECIBELS = 24.0
WAV_HEADER_PREFIX = b"RIFF"
PREFERRED_MACOS_VOICES = (
    "Tingting",
    "Meijia",
    "Sin-ji",
    "Shelley",
    "Sandy",
    "Flo",
)

STYLE_PROMPTS = {
    "tearful_soft": "轻微哭腔，声音放软放慢，像努力忍住眼泪但仍认真陪着对方。",
    "trembling_soft": "声音轻微发颤，带一点哽咽和停顿，但不要夸张哭喊。",
    "laugh_soft": "带一点轻笑和笑意，像被逗笑后温柔接话，不要大笑或表演腔。",
    "relieved_smile": "像松了一口气后带着笑说话，温柔、释然、语尾柔和。",
    "soft_slow": "语气轻柔、稍慢，像贴近安慰，停顿自然，不要播音腔。",
    "soft_breath": "轻声、带一点害羞气息，句尾柔和，像在近距离说悄悄话。",
    "natural_bright": "自然明亮，带微笑感，节奏轻快但不夸张。",
    "sweet_close": "亲密、甜一点，距离感近，但不要幼稚或过度撒娇。",
    "low_short": "声音放低，短句，带轻微委屈或不满，语气真实。",
    "natural_soft": "自然柔和，像真人聊天，保留呼吸感和细微停顿，不要机械朗读。",
}

EMOTION_STYLE_DEFAULTS = {
    "concerned": "tearful_soft",
    "comforting": "soft_slow",
    "relieved": "relieved_smile",
    "laughing": "laugh_soft",
    "sad": "soft_slow",
    "shy": "soft_breath",
    "angry": "low_short",
    "spoiled": "sweet_close",
    "happy": "natural_bright",
    "neutral": "natural_soft",
}


class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class TtsRequest:
    def __init__(
        self,
        text: str,
        voice: str,
        emotion: str,
        emotion_state: str,
        emotion_intensity: float,
        voice_style: str,
        style_prompt: str,
        speed: float,
        volume: float,
        output_gain_decibels: float,
        motion: str,
        face: str,
        gaze: str,
        raw_payload: Dict[str, Any],
    ) -> None:
        self.text = text
        self.voice = voice
        self.emotion = emotion
        self.emotion_state = emotion_state
        self.emotion_intensity = emotion_intensity
        self.voice_style = voice_style
        self.style_prompt = style_prompt
        self.speed = speed
        self.volume = volume
        self.output_gain_decibels = output_gain_decibels
        self.motion = motion
        self.face = face
        self.gaze = gaze
        self.raw_payload = raw_payload

    def to_engine_payload(self) -> Dict[str, Any]:
        payload = dict(self.raw_payload)
        payload.update(
            {
                "text": self.text,
                "voice": self.voice,
                "emotion": self.emotion,
                "emotionState": self.emotion_state,
                "emotionIntensity": self.emotion_intensity,
                "voiceStyle": self.voice_style,
                "stylePrompt": self.style_prompt,
                "speed": self.speed,
                "volume": self.volume,
                "outputGainDecibels": self.output_gain_decibels,
                "motion": self.motion,
                "face": self.face,
                "gaze": self.gaze,
            }
        )
        return payload

    def with_voice(self, voice: str) -> "TtsRequest":
        return TtsRequest(
            text=self.text,
            voice=voice,
            emotion=self.emotion,
            emotion_state=self.emotion_state,
            emotion_intensity=self.emotion_intensity,
            voice_style=self.voice_style,
            style_prompt=self.style_prompt,
            speed=self.speed,
            volume=self.volume,
            output_gain_decibels=self.output_gain_decibels,
            motion=self.motion,
            face=self.face,
            gaze=self.gaze,
            raw_payload=self.raw_payload,
        )


class TtsEngine:
    name = "base"

    def synthesize(self, request: TtsRequest) -> bytes:
        raise NotImplementedError

    def warmup(self, default_voice: str) -> Dict[str, Any]:
        return {"warmed": False, "reason": "engine_has_no_warmup"}


def build_minimax_speech_text(request: TtsRequest) -> str:
    """Add private MiniMax sound cues without changing client subtitles."""
    text = (request.text or "").strip()
    if not text:
        return text

    if text.startswith("("):
        return text

    style = (request.voice_style or "").strip().lower()
    emotion = (request.emotion or "").strip().lower()
    emotion_state = (request.emotion_state or "").strip().lower()
    intensity = request.emotion_intensity

    cue = ""
    if style in {"tearful_soft", "trembling_soft"} and intensity >= 0.72:
        cue = "(sighs)"
    elif style == "laugh_soft" and intensity >= 0.48:
        cue = "(chuckles)"
    elif style == "relieved_smile" and intensity >= 0.55:
        cue = "(sighs)"
    elif style == "natural_bright" and intensity >= 0.78:
        cue = "(chuckles)"
    elif emotion in {"laughing", "happy"} and emotion_state == "happy" and intensity >= 0.82:
        cue = "(chuckles)"

    return f"{cue} {text}" if cue else text


class MockWavEngine(TtsEngine):
    """Deterministic WAV generator used to validate the app/backend contract."""

    name = "mock"

    def __init__(self, sample_rate: int = 22050) -> None:
        self.sample_rate = sample_rate

    def synthesize(self, request: TtsRequest) -> bytes:
        duration_seconds = estimate_duration_seconds(request)
        frequency = resolve_mock_frequency(request)
        amplitude = int(min(30000, 12000 * clamp(request.volume, 0.05, MAX_SYNTHESIS_VOLUME)))
        total_samples = max(1, int(self.sample_rate * duration_seconds))

        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as handle:
            temp_path = Path(handle.name)

        try:
            with wave.open(str(temp_path), "wb") as wav_file:
                wav_file.setnchannels(1)
                wav_file.setsampwidth(2)
                wav_file.setframerate(self.sample_rate)
                for index in range(total_samples):
                    progress = index / max(1, total_samples - 1)
                    envelope = math.sin(math.pi * progress)
                    vibrato = math.sin(index / self.sample_rate * 2 * math.pi * 4.2) * 7.0
                    sample = int(amplitude * envelope * math.sin(index / self.sample_rate * 2 * math.pi * (frequency + vibrato)))
                    wav_file.writeframesraw(struct.pack("<h", sample))

            return temp_path.read_bytes()
        finally:
            try:
                temp_path.unlink()
            except OSError:
                pass


class MacOsSayEngine(TtsEngine):
    """Low-latency desktop voice engine for app playback acceptance."""

    name = "macos_say"

    def __init__(self, voice: str = "", timeout_seconds: int = 30) -> None:
        self.voice = voice or choose_macos_voice()
        self.timeout_seconds = timeout_seconds

    def synthesize(self, request: TtsRequest) -> bytes:
        with tempfile.TemporaryDirectory(prefix="aicompanion_say_") as temp_dir:
            temp_root = Path(temp_dir)
            aiff_path = temp_root / "speech.aiff"
            wav_path = temp_root / "speech.wav"

            say_command = ["/usr/bin/say"]
            if self.voice:
                say_command.extend(["-v", self.voice])

            say_command.extend(["-r", str(resolve_macos_say_rate(request)), "-o", str(aiff_path), request.text])
            subprocess.run(
                say_command,
                check=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                universal_newlines=True,
                timeout=self.timeout_seconds,
            )
            subprocess.run(
                ["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@24000", str(aiff_path), str(wav_path)],
                check=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                universal_newlines=True,
                timeout=self.timeout_seconds,
            )

            wav_bytes = wav_path.read_bytes()
            if not is_wav_bytes(wav_bytes):
                raise ValueError("macOS say did not produce WAV audio.")

            return wav_bytes


class ForwardHttpEngine(TtsEngine):
    name = "forward"

    def __init__(self, upstream_url: str, timeout_seconds: int) -> None:
        if not upstream_url:
            raise ValueError("--upstream is required for forward engine.")

        self.upstream_url = upstream_url
        self.timeout_seconds = timeout_seconds

    def synthesize(self, request: TtsRequest) -> bytes:
        body = json.dumps(request.to_engine_payload(), ensure_ascii=False).encode("utf-8")
        upstream_request = urllib.request.Request(
            self.upstream_url,
            data=body,
            method="POST",
            headers={"Content-Type": "application/json; charset=utf-8"},
        )

        with urllib.request.urlopen(upstream_request, timeout=self.timeout_seconds) as response:
            wav_bytes = response.read()

        if not is_wav_bytes(wav_bytes):
            raise ValueError("Forwarded TTS response was not WAV audio.")

        return wav_bytes


class MiniMaxWebSocketConnection:
    """Minimal RFC 6455 WebSocket client for MiniMax TTS streaming."""

    def __init__(self, endpoint: str, api_key: str, timeout_seconds: int) -> None:
        self.endpoint = endpoint
        self.api_key = api_key
        self.timeout_seconds = timeout_seconds
        self.socket: Optional[socket.socket] = None
        self.receive_buffer = bytearray()

    def connect(self) -> Dict[str, Any]:
        parsed = urlparse(self.endpoint)
        if parsed.scheme != "wss":
            raise ValueError("MiniMax endpoint must use wss://.")

        host = parsed.hostname
        if not host:
            raise ValueError("MiniMax endpoint host is missing.")

        port = parsed.port or 443
        path = parsed.path or "/"
        if parsed.query:
            path += "?" + parsed.query

        raw_socket = socket.create_connection((host, port), timeout=self.timeout_seconds)
        ssl_context = __import__("ssl").create_default_context()
        self.socket = ssl_context.wrap_socket(raw_socket, server_hostname=host)
        self.socket.settimeout(self.timeout_seconds)

        websocket_key = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
        request = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {host}\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {websocket_key}\r\n"
            "Sec-WebSocket-Version: 13\r\n"
            f"Authorization: Bearer {self.api_key}\r\n"
            "\r\n"
        ).encode("ascii")
        self.socket.sendall(request)

        response = self._read_http_response()
        if b" 101 " not in response.split(b"\r\n", 1)[0]:
            status_line = response.split(b"\r\n", 1)[0].decode("utf-8", errors="replace")
            raise ConnectionError(f"MiniMax WebSocket handshake failed: {status_line}")

        expected_accept = base64.b64encode(
            hashlib.sha1((websocket_key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode("ascii")).digest()
        ).decode("ascii")
        if f"sec-websocket-accept: {expected_accept}".lower() not in response.decode(
            "utf-8", errors="ignore"
        ).lower():
            raise ConnectionError("MiniMax WebSocket handshake returned an invalid accept key.")

        return self.recv_json()

    def send_json(self, payload: Dict[str, Any]) -> None:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self._send_frame(opcode=0x1, payload=data)

    def recv_json(self) -> Dict[str, Any]:
        message = bytearray()
        while True:
            fin, opcode, payload = self._recv_frame()
            if opcode == 0x1:
                message.extend(payload)
                if not fin:
                    continue
                return json.loads(bytes(message).decode("utf-8"))
            if opcode == 0x0:
                message.extend(payload)
                if not fin:
                    continue
                return json.loads(bytes(message).decode("utf-8"))
            if opcode == 0x2:
                return json.loads(payload.decode("utf-8"))
            if opcode == 0x8:
                raise ConnectionError("MiniMax WebSocket closed.")
            if opcode == 0x9:
                self._send_frame(opcode=0xA, payload=payload)

    def close(self) -> None:
        if self.socket is None:
            return

        try:
            self._send_frame(opcode=0x8, payload=b"")
        except OSError:
            pass

        try:
            self.socket.close()
        finally:
            self.socket = None

    def _read_http_response(self) -> bytes:
        if self.socket is None:
            raise ConnectionError("MiniMax WebSocket is not connected.")

        chunks = []
        response = b""
        while b"\r\n\r\n" not in response:
            chunk = self.socket.recv(4096)
            if not chunk:
                break
            chunks.append(chunk)
            response = b"".join(chunks)

        header, separator, remaining = response.partition(b"\r\n\r\n")
        if separator:
            self.receive_buffer.extend(remaining)
            return header + separator

        return response

    def _send_frame(self, opcode: int, payload: bytes) -> None:
        if self.socket is None:
            raise ConnectionError("MiniMax WebSocket is not connected.")

        header = bytearray([0x80 | opcode])
        length = len(payload)
        if length < 126:
            header.append(0x80 | length)
        elif length <= 0xFFFF:
            header.append(0x80 | 126)
            header.extend(length.to_bytes(2, "big"))
        else:
            header.append(0x80 | 127)
            header.extend(length.to_bytes(8, "big"))

        mask = secrets.token_bytes(4)
        masked_payload = bytes(byte ^ mask[index % 4] for index, byte in enumerate(payload))
        self.socket.sendall(bytes(header) + mask + masked_payload)

    def _recv_frame(self) -> Tuple[bool, int, bytes]:
        if self.socket is None:
            raise ConnectionError("MiniMax WebSocket is not connected.")

        header = self._recv_exact(2)
        first_byte, second_byte = header
        fin = (first_byte & 0x80) != 0
        opcode = first_byte & 0x0F
        length = second_byte & 0x7F
        masked = (second_byte & 0x80) != 0

        if length == 126:
            length = int.from_bytes(self._recv_exact(2), "big")
        elif length == 127:
            length = int.from_bytes(self._recv_exact(8), "big")

        mask = self._recv_exact(4) if masked else b""
        payload = self._recv_exact(length) if length else b""
        if masked:
            payload = bytes(byte ^ mask[index % 4] for index, byte in enumerate(payload))

        return fin, opcode, payload

    def _recv_exact(self, byte_count: int) -> bytes:
        if self.socket is None:
            raise ConnectionError("MiniMax WebSocket is not connected.")

        data = bytearray()
        if self.receive_buffer:
            take = min(byte_count, len(self.receive_buffer))
            data.extend(self.receive_buffer[:take])
            del self.receive_buffer[:take]

        while len(data) < byte_count:
            chunk = self.socket.recv(byte_count - len(data))
            if not chunk:
                raise ConnectionError("MiniMax WebSocket closed while reading.")
            data.extend(chunk)

        return bytes(data)


class MiniMaxWebSocketEngine(TtsEngine):
    """Persistent MiniMax Speech WebSocket engine for realistic low-latency voice."""

    name = "minimax"

    def __init__(
        self,
        api_key: str,
        endpoint: str = DEFAULT_MINIMAX_ENDPOINT,
        model: str = DEFAULT_MINIMAX_MODEL,
        default_voice: str = DEFAULT_MINIMAX_VOICE,
        audio_format: str = "wav",
        sample_rate: int = 32000,
        bitrate: int = 128000,
        timeout_seconds: int = 30,
    ) -> None:
        self.api_key = api_key
        self.endpoint = endpoint
        self.model = model
        self.default_voice = default_voice
        self.audio_format = audio_format
        self.sample_rate = sample_rate
        self.bitrate = bitrate
        self.timeout_seconds = timeout_seconds
        self.lock = threading.Lock()
        self.connection: Optional[MiniMaxWebSocketConnection] = None
        self.connection_signature: Optional[Tuple[str, float, float]] = None

    def synthesize(self, request: TtsRequest) -> bytes:
        if not self.api_key:
            raise ValueError("MINIMAX_API_KEY is required for MiniMax TTS.")

        with self.lock:
            try:
                return self._synthesize_with_connection(request)
            except ValueError as error:
                if "voice id not exist" in str(error).lower() and request.voice != self.default_voice:
                    self._reset_connection()
                    return self._synthesize_with_connection(request.with_voice(self.default_voice))
                raise
            except (ConnectionError, OSError, TimeoutError, json.JSONDecodeError):
                self._reset_connection()
                return self._synthesize_with_connection(request)

    def warmup(self, default_voice: str) -> Dict[str, Any]:
        if not self.api_key:
            raise ValueError("MINIMAX_API_KEY is required for MiniMax TTS.")

        request = TtsRequest(
            text="嗯。",
            voice=default_voice or self.default_voice,
            emotion="warm",
            emotion_state="Happy",
            emotion_intensity=0.35,
            voice_style="natural_soft",
            style_prompt=STYLE_PROMPTS["natural_soft"],
            speed=1.0,
            volume=1.0,
            output_gain_decibels=0.0,
            motion="idle_soft",
            face="sweet_soft",
            gaze="look_at_user",
            raw_payload={},
        )

        with self.lock:
            try:
                self._ensure_connection(request)
            except (ConnectionError, OSError, TimeoutError, json.JSONDecodeError):
                self._reset_connection()
                self._ensure_connection(request)

        return {
            "warmed": True,
            "endpoint": self.endpoint,
            "model": self.model,
            "voice": request.voice,
        }

    def _synthesize_with_connection(self, request: TtsRequest) -> bytes:
        connection = self._ensure_connection(request)
        connection.send_json({"event": "task_continue", "text": build_minimax_speech_text(request)})

        chunks: List[bytes] = []
        while True:
            response = connection.recv_json()
            base_response = response.get("base_resp") or {}
            status_code = base_response.get("status_code")
            if status_code not in (None, 0):
                status_message = base_response.get("status_msg") or "MiniMax synthesis failed."
                raise ValueError(f"MiniMax TTS failed: {status_code} {status_message}")

            audio_hex = (response.get("data") or {}).get("audio")
            if audio_hex:
                chunks.append(bytes.fromhex(audio_hex))

            if response.get("is_final"):
                break

        audio_bytes = b"".join(chunks)
        if self.audio_format == "wav":
            audio_bytes = finalize_wav_lengths(audio_bytes)
            if not is_wav_bytes(audio_bytes):
                raise ValueError("MiniMax did not produce WAV audio.")

        return audio_bytes

    def _ensure_connection(self, request: TtsRequest) -> MiniMaxWebSocketConnection:
        signature = self._build_connection_signature(request)
        if self.connection is not None and self.connection_signature == signature:
            return self.connection
        if self.connection is not None:
            self._reset_connection()

        connection = MiniMaxWebSocketConnection(self.endpoint, self.api_key, self.timeout_seconds)
        connected = connection.connect()
        if connected.get("event") != "connected_success":
            raise ConnectionError(f"MiniMax connection failed: {connected}")

        connection.send_json(
            {
                "event": "task_start",
                "model": self.model,
                "language_boost": "Chinese",
                "voice_setting": {
                    "voice_id": signature[0],
                    "speed": signature[1],
                    "vol": signature[2],
                    "pitch": 0,
                    "english_normalization": False,
                },
                "audio_setting": {
                    "sample_rate": self.sample_rate,
                    "bitrate": self.bitrate,
                    "format": self.audio_format,
                    "channel": 1,
                },
            }
        )
        started = connection.recv_json()
        if started.get("event") != "task_started":
            connection.close()
            raise ConnectionError(f"MiniMax task_start failed: {started}")

        self.connection = connection
        self.connection_signature = signature
        return connection

    def _reset_connection(self) -> None:
        if self.connection is None:
            return

        self.connection.close()
        self.connection = None
        self.connection_signature = None

    def _build_connection_signature(self, request: TtsRequest) -> Tuple[str, float, float]:
        voice = request.voice or self.default_voice
        speed = round(clamp(request.speed, 0.5, 1.5), 2)
        volume = round(clamp(request.volume, 0.05, MAX_SYNTHESIS_VOLUME), 2)
        return voice, speed, volume


class CommandEngine(TtsEngine):
    name = "command"

    def __init__(self, command_template: str, timeout_seconds: int) -> None:
        if not command_template:
            raise ValueError("--command is required for command engine.")

        self.command_template = command_template
        self.timeout_seconds = timeout_seconds

    def synthesize(self, request: TtsRequest) -> bytes:
        with tempfile.TemporaryDirectory(prefix="aicompanion_tts_") as temp_dir:
            input_path = Path(temp_dir) / "request.json"
            output_path = Path(temp_dir) / "output.wav"
            input_path.write_text(
                json.dumps(request.to_engine_payload(), ensure_ascii=False, indent=2),
                encoding="utf-8",
            )

            command = self.command_template.format(
                input_json=str(input_path),
                output_wav=str(output_path),
            )
            result = subprocess.run(
                shlex.split(command),
                check=False,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                universal_newlines=True,
                timeout=self.timeout_seconds,
            )
            if result.returncode != 0:
                raise RuntimeError(f"TTS command failed: {result.stderr.strip() or result.stdout.strip()}")

            wav_bytes = output_path.read_bytes()
            if not is_wav_bytes(wav_bytes):
                raise ValueError("TTS command did not produce WAV audio.")

            return wav_bytes


class CosyVoiceEngine(TtsEngine):
    """Persistent CosyVoice engine that loads the model once at server startup."""

    name = "cosyvoice"

    def __init__(
        self,
        repo_path: str,
        model_dir: str,
        mode: str,
        prompt_wav: str,
        prompt_text: str,
        speaker: str,
    ) -> None:
        if not repo_path:
            raise ValueError("--cosyvoice-repo is required for cosyvoice engine.")
        if not model_dir:
            raise ValueError("--cosyvoice-model-dir is required for cosyvoice engine.")

        self.repo_path = repo_path
        self.model_dir = model_dir
        self.mode = mode
        self.prompt_wav = prompt_wav
        self.prompt_text = prompt_text
        self.speaker = speaker
        self.lock = threading.Lock()

        sys.path.insert(0, str(Path(repo_path).expanduser().resolve()))
        sys.path.insert(0, str(Path(repo_path).expanduser().resolve() / "third_party" / "Matcha-TTS"))

        from cosyvoice.cli.cosyvoice import AutoModel
        from cosyvoice_infer import resolve_cosyvoice_mode, resolve_prompt_wav

        self.mode = resolve_cosyvoice_mode({"promptWav": prompt_wav}, mode, model_dir)
        resolved_prompt_wav = resolve_prompt_wav({"promptWav": prompt_wav}, prompt_wav)
        if self.mode in ("zero_shot", "instruct2") and not resolved_prompt_wav:
            raise ValueError(f"{self.mode} mode requires --prompt-wav or AI_COMPANION_HEROINE_PROMPT_WAV.")

        self.prompt_wav = resolved_prompt_wav
        self.model = AutoModel(model_dir=model_dir)

    def synthesize(self, request: TtsRequest) -> bytes:
        from cosyvoice_infer import (
            build_cosyvoice_instruction,
            resolve_prompt_text,
            resolve_speaker,
            write_cosyvoice_output,
        )

        payload = request.to_engine_payload()
        speed = request.speed

        with self.lock:
            if self.mode == "zero_shot":
                chunks = self.model.inference_zero_shot(
                    request.text,
                    resolve_prompt_text(payload, self.prompt_text),
                    self.prompt_wav,
                    stream=False,
                    speed=speed,
                )
            elif self.mode == "instruct2":
                chunks = self.model.inference_instruct2(
                    request.text,
                    build_cosyvoice_instruction(payload),
                    self.prompt_wav,
                    stream=False,
                    speed=speed,
                )
            elif self.mode == "instruct":
                chunks = self.model.inference_instruct(
                    request.text,
                    resolve_speaker(payload, self.speaker),
                    build_cosyvoice_instruction(payload),
                    stream=False,
                    speed=speed,
                )
            elif self.mode == "sft":
                chunks = self.model.inference_sft(
                    request.text,
                    resolve_speaker(payload, self.speaker),
                    stream=False,
                    speed=speed,
                )
            else:
                raise ValueError(f"Unsupported CosyVoice mode: {self.mode}")

            with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as handle:
                output_path = Path(handle.name)

            try:
                write_cosyvoice_output(self.model, chunks, str(output_path))
                wav_bytes = output_path.read_bytes()
            finally:
                try:
                    output_path.unlink()
                except OSError:
                    pass

        if not is_wav_bytes(wav_bytes):
            raise ValueError("CosyVoice did not produce WAV audio.")

        return wav_bytes


class ExpressiveTtsHandler(BaseHTTPRequestHandler):
    server_version = "AICompanionExpressiveTts/1.0"

    def do_GET(self) -> None:
        normalized_path = self.path.rstrip("/")
        if normalized_path == "/warmup":
            self.handle_warmup()
            return

        if normalized_path != "/health":
            self.send_json(404, {"error": {"message": "Not found"}})
            return

        config = self.server.tts_config  # type: ignore[attr-defined]
        self.send_json(
            200,
            {
                "ok": True,
                "engine": config.engine.name,
                "default_voice": config.default_voice,
                "tts_path": "/tts",
                "warmup_path": "/warmup",
            },
        )

    def do_POST(self) -> None:
        normalized_path = self.path.rstrip("/")
        if normalized_path == "/warmup":
            self.handle_warmup()
            return

        if normalized_path not in ("/tts", "/v1/tts"):
            self.send_json(404, {"error": {"message": "Not found"}})
            return

        try:
            content_length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.send_json(400, {"error": {"message": "Invalid Content-Length."}})
            return

        if content_length <= 0:
            self.send_json(400, {"error": {"message": "Empty request body."}})
            return

        if content_length > MAX_REQUEST_BYTES:
            self.send_json(413, {"error": {"message": "Request body too large."}})
            return

        try:
            body = self.rfile.read(content_length)
            payload = json.loads(body.decode("utf-8"))
        except json.JSONDecodeError:
            self.send_json(400, {"error": {"message": "Invalid JSON payload."}})
            return

        try:
            request = normalize_tts_request(payload, self.server.tts_config.default_voice)  # type: ignore[attr-defined]
            started_at = time.monotonic()
            wav_bytes = self.server.tts_config.engine.synthesize(request)  # type: ignore[attr-defined]
            wav_bytes = apply_wav_gain_db(wav_bytes, request.output_gain_decibels)
            elapsed_ms = int((time.monotonic() - started_at) * 1000)
        except json.JSONDecodeError as exception:
            self.send_json(502, {"error": {"message": f"TTS provider returned invalid JSON: {exception}"}})
            return
        except ValueError as exception:
            self.send_json(400, {"error": {"message": str(exception)}})
            return
        except urllib.error.HTTPError as exception:
            self.send_json(exception.code, {"error": {"message": exception.reason or "Upstream TTS failed."}})
            return
        except Exception as exception:
            self.send_json(502, {"error": {"message": f"TTS synthesis failed: {exception}"}})
            return

        self.log_message("synthesized style=%s voice=%s in %sms", request.voice_style, request.voice, elapsed_ms)
        self.send_response(200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(len(wav_bytes)))
        self.end_headers()
        self.wfile.write(wav_bytes)

    def handle_warmup(self) -> None:
        try:
            config = self.server.tts_config  # type: ignore[attr-defined]
            started_at = time.monotonic()
            warmup = config.engine.warmup(config.default_voice)
            elapsed_ms = int((time.monotonic() - started_at) * 1000)
        except Exception as exception:
            self.send_json(502, {"error": {"message": f"TTS warmup failed: {exception}"}})
            return

        payload = {
            "ok": True,
            "engine": config.engine.name,
            "elapsed_ms": elapsed_ms,
            **warmup,
        }
        self.log_message("warmup engine=%s warmed=%s in %sms", config.engine.name, payload.get("warmed"), elapsed_ms)
        self.send_json(200, payload)

    def send_json(self, status: int, payload: Dict[str, Any]) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class ServerConfig:
    def __init__(self, engine: TtsEngine, default_voice: str) -> None:
        self.engine = engine
        self.default_voice = default_voice


def normalize_tts_request(payload: Dict[str, Any], default_voice: str) -> TtsRequest:
    if not isinstance(payload, dict):
        raise ValueError("Request body must be a JSON object.")

    text = normalize_string(payload.get("text"))
    if not text:
        raise ValueError("Field 'text' is required.")

    emotion = normalize_string(payload.get("emotion")) or normalize_string(payload.get("emotionState")) or "neutral"
    emotion_state = normalize_string(payload.get("emotionState")) or normalize_emotion_state(emotion)
    voice_style = normalize_string(payload.get("voiceStyle")) or resolve_default_voice_style(emotion_state, emotion)
    style_prompt = normalize_string(payload.get("stylePrompt")) or STYLE_PROMPTS.get(voice_style, STYLE_PROMPTS["natural_soft"])

    return TtsRequest(
        text=text,
        voice=normalize_voice_id(payload.get("voice"), default_voice),
        emotion=emotion,
        emotion_state=emotion_state,
        emotion_intensity=clamp(parse_float(payload.get("emotionIntensity"), 0.5), 0.0, 1.0),
        voice_style=voice_style,
        style_prompt=style_prompt,
        speed=clamp(parse_float(payload.get("speed"), 1.0), 0.5, 1.5),
        volume=clamp(parse_float(payload.get("volume"), 1.0), 0.0, MAX_SYNTHESIS_VOLUME),
        output_gain_decibels=clamp(
            parse_float(payload.get("outputGainDecibels"), 0.0),
            -MAX_OUTPUT_GAIN_DECIBELS,
            MAX_OUTPUT_GAIN_DECIBELS,
        ),
        motion=normalize_string(payload.get("motion")) or "idle_soft",
        face=normalize_string(payload.get("face")) or "neutral_soft",
        gaze=normalize_string(payload.get("gaze")) or "look_at_user",
        raw_payload=dict(payload),
    )


def normalize_voice_id(value: Any, default_voice: str) -> str:
    voice = normalize_string(value)
    if not voice:
        return default_voice

    local_aliases = {
        "xiaolian_default",
        "fallback_voice",
    }
    if voice in local_aliases:
        return default_voice

    return voice


def normalize_string(value: Any) -> str:
    if value is None:
        return ""

    return str(value).strip()


def parse_float(value: Any, fallback: float) -> float:
    if value is None:
        return fallback

    try:
        return float(value)
    except (TypeError, ValueError):
        return fallback


def clamp(value: float, minimum: float, maximum: float) -> float:
    return max(minimum, min(maximum, value))


def normalize_emotion_state(value: str) -> str:
    normalized = value.strip().lower()
    if not normalized:
        return "Neutral"

    return {
        "sad": "Sad",
        "concerned": "Sad",
        "lonely": "Sad",
        "shy": "Shy",
        "bashful": "Shy",
        "angry": "Angry",
        "upset": "Angry",
        "spoiled": "Spoiled",
        "comforting": "Spoiled",
        "happy": "Happy",
        "warm": "Happy",
        "neutral": "Neutral",
    }.get(normalized, value.strip())


def resolve_default_voice_style(emotion_state: str, emotion: str) -> str:
    normalized_state = emotion_state.strip().lower()
    normalized_emotion = emotion.strip().lower()
    return EMOTION_STYLE_DEFAULTS.get(
        normalized_state,
        EMOTION_STYLE_DEFAULTS.get(normalized_emotion, "natural_soft"),
    )


def estimate_duration_seconds(request: TtsRequest) -> float:
    base = len(request.text) * 0.115
    style_multiplier = {
        "soft_slow": 1.25,
        "soft_breath": 1.16,
        "sweet_close": 1.08,
        "low_short": 0.86,
        "natural_bright": 0.9,
    }.get(request.voice_style, 1.0)
    return clamp(base * style_multiplier / max(0.5, request.speed), 0.8, 8.0)


def resolve_mock_frequency(request: TtsRequest) -> float:
    base = {
        "soft_slow": 260.0,
        "soft_breath": 310.0,
        "sweet_close": 330.0,
        "low_short": 220.0,
        "natural_bright": 360.0,
    }.get(request.voice_style, 300.0)
    return base + request.emotion_intensity * 40.0


def choose_macos_voice() -> str:
    try:
        output = subprocess.check_output(
            ["/usr/bin/say", "-v", "?"],
            universal_newlines=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.CalledProcessError):
        return ""

    available = output.splitlines()
    for preferred in PREFERRED_MACOS_VOICES:
        if any(line.startswith(preferred) for line in available):
            return preferred

    for line in available:
        if "zh_CN" in line:
            return line.split()[0]

    return ""


def resolve_macos_say_rate(request: TtsRequest) -> int:
    style_rate = {
        "soft_slow": 158,
        "soft_breath": 164,
        "sweet_close": 168,
        "low_short": 174,
        "natural_bright": 182,
    }.get(request.voice_style, 172)
    return int(clamp(style_rate * request.speed, 120, 230))


def is_wav_bytes(data: bytes) -> bool:
    return len(data) >= 12 and data.startswith(WAV_HEADER_PREFIX) and data[8:12] == b"WAVE"


def apply_wav_gain_db(data: bytes, gain_db: float) -> bytes:
    if abs(gain_db) < 0.01 or not is_wav_bytes(data):
        return data

    try:
        with wave.open(io.BytesIO(data), "rb") as wav_file:
            params = wav_file.getparams()
            frames = wav_file.readframes(params.nframes)
    except wave.Error:
        return data

    if params.comptype != "NONE":
        return data

    factor = math.pow(10.0, gain_db / 20.0)
    amplified_frames = amplify_pcm_frames(frames, params.sampwidth, factor)
    if amplified_frames == frames:
        return data

    output = io.BytesIO()
    with wave.open(output, "wb") as wav_file:
        wav_file.setparams(params)
        wav_file.writeframes(amplified_frames)
    return output.getvalue()


def amplify_pcm_frames(frames: bytes, sample_width: int, factor: float) -> bytes:
    if sample_width == 1:
        amplified = bytearray(len(frames))
        for index, byte in enumerate(frames):
            sample = byte - 128
            boosted = clamp_int(round(sample * factor), -128, 127)
            amplified[index] = boosted + 128
        return bytes(amplified)

    if sample_width not in (2, 3, 4):
        return frames

    minimum = -(1 << (sample_width * 8 - 1))
    maximum = (1 << (sample_width * 8 - 1)) - 1
    amplified = bytearray()
    whole_sample_bytes = len(frames) - (len(frames) % sample_width)

    for index in range(0, whole_sample_bytes, sample_width):
        raw_sample = frames[index : index + sample_width]
        if sample_width == 3:
            sign_extension = b"\xff" if raw_sample[-1] & 0x80 else b"\x00"
            sample = int.from_bytes(raw_sample + sign_extension, "little", signed=True)
            boosted = clamp_int(round(sample * factor), minimum, maximum)
            amplified.extend(boosted.to_bytes(4, "little", signed=True)[:3])
        else:
            sample = int.from_bytes(raw_sample, "little", signed=True)
            boosted = clamp_int(round(sample * factor), minimum, maximum)
            amplified.extend(boosted.to_bytes(sample_width, "little", signed=True))

    amplified.extend(frames[whole_sample_bytes:])
    return bytes(amplified)


def clamp_int(value: int, minimum: int, maximum: int) -> int:
    return max(minimum, min(maximum, int(value)))


def finalize_wav_lengths(data: bytes) -> bytes:
    if not is_wav_bytes(data) or len(data) > 0xFFFFFFFF:
        return data

    fixed = bytearray(data)
    fixed[4:8] = (len(fixed) - 8).to_bytes(4, "little")

    offset = 12
    while offset + 8 <= len(fixed):
        chunk_id = bytes(fixed[offset : offset + 4])
        chunk_size = int.from_bytes(fixed[offset + 4 : offset + 8], "little")
        data_start = offset + 8

        if chunk_id == b"data":
            fixed[offset + 4 : offset + 8] = max(0, len(fixed) - data_start).to_bytes(4, "little")
            break

        if chunk_size == 0xFFFFFFFF:
            break

        next_offset = data_start + chunk_size + (chunk_size % 2)
        if next_offset <= offset:
            break
        offset = next_offset

    return bytes(fixed)


def build_engine(args: argparse.Namespace) -> TtsEngine:
    if args.engine == "mock":
        return MockWavEngine(sample_rate=args.sample_rate)

    if args.engine == "macos_say":
        return MacOsSayEngine(voice=args.macos_voice, timeout_seconds=args.timeout)

    if args.engine == "forward":
        return ForwardHttpEngine(args.upstream, args.timeout)

    if args.engine == "command":
        command_template = args.command or os.environ.get("AI_COMPANION_TTS_COMMAND", "")
        return CommandEngine(command_template, args.timeout)

    if args.engine == "cosyvoice":
        return CosyVoiceEngine(
            repo_path=args.cosyvoice_repo,
            model_dir=args.cosyvoice_model_dir,
            mode=args.cosyvoice_mode,
            prompt_wav=args.prompt_wav,
            prompt_text=args.prompt_text,
            speaker=args.speaker,
        )

    if args.engine == "minimax":
        api_key = os.environ.get(args.minimax_api_key_env, "").strip()
        return MiniMaxWebSocketEngine(
            api_key=api_key,
            endpoint=args.minimax_endpoint,
            model=args.minimax_model,
            default_voice=args.default_voice or DEFAULT_MINIMAX_VOICE,
            audio_format=args.minimax_format,
            sample_rate=args.minimax_sample_rate,
            bitrate=args.minimax_bitrate,
            timeout_seconds=args.timeout,
        )

    raise ValueError(f"Unsupported engine: {args.engine}")


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run the AI Companion expressive TTS adapter.")
    parser.add_argument("--host", default=DEFAULT_HOST, help="Host to bind. Use 0.0.0.0 for iPhone testing.")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="Port to listen on.")
    parser.add_argument(
        "--engine",
        choices=("mock", "macos_say", "forward", "command", "cosyvoice", "minimax"),
        default="mock",
        help="TTS engine mode.",
    )
    parser.add_argument("--default-voice", default=DEFAULT_VOICE, help="Default heroine voice id.")
    parser.add_argument("--sample-rate", type=int, default=22050, help="Mock engine sample rate.")
    parser.add_argument("--upstream", default="", help="Forward engine upstream URL that returns WAV bytes.")
    parser.add_argument("--macos-voice", default="", help="macOS say voice name for the low-latency macos_say engine.")
    parser.add_argument(
        "--command",
        default="",
        help="Trusted local command for command engine. Use {input_json} and {output_wav} placeholders.",
    )
    parser.add_argument("--timeout", type=int, default=120, help="Engine timeout in seconds.")
    parser.add_argument(
        "--cosyvoice-repo",
        default=os.environ.get("COSYVOICE_REPO", ""),
        help="CosyVoice repo path for persistent cosyvoice engine.",
    )
    parser.add_argument(
        "--cosyvoice-model-dir",
        default=os.environ.get("COSYVOICE_MODEL_DIR", ""),
        help="CosyVoice model directory for persistent cosyvoice engine.",
    )
    parser.add_argument(
        "--cosyvoice-mode",
        choices=("auto", "zero_shot", "instruct2", "instruct", "sft"),
        default=os.environ.get("COSYVOICE_MODE", "auto"),
        help="CosyVoice inference mode.",
    )
    parser.add_argument(
        "--prompt-wav",
        default=os.environ.get("AI_COMPANION_HEROINE_PROMPT_WAV", ""),
        help="Licensed heroine reference WAV for CosyVoice zero-shot/instruct2.",
    )
    parser.add_argument(
        "--prompt-text",
        default=os.environ.get("AI_COMPANION_HEROINE_PROMPT_TEXT", ""),
        help="Exact transcript of the heroine reference WAV.",
    )
    parser.add_argument("--speaker", default="", help="CosyVoice SFT/instruct speaker name.")
    parser.add_argument(
        "--minimax-endpoint",
        default=os.environ.get("MINIMAX_TTS_ENDPOINT", DEFAULT_MINIMAX_ENDPOINT),
        help="MiniMax T2A WebSocket endpoint. Default is the China mainland endpoint for mainland-issued keys.",
    )
    parser.add_argument(
        "--minimax-api-key-env",
        default="MINIMAX_API_KEY",
        help="Environment variable that contains the MiniMax API key.",
    )
    parser.add_argument(
        "--minimax-model",
        default=os.environ.get("MINIMAX_TTS_MODEL", DEFAULT_MINIMAX_MODEL),
        help="MiniMax speech model.",
    )
    parser.add_argument(
        "--minimax-format",
        choices=("wav", "mp3", "pcm"),
        default=os.environ.get("MINIMAX_TTS_FORMAT", "wav"),
        help="MiniMax response audio format. App HTTP playback uses wav first.",
    )
    parser.add_argument("--minimax-sample-rate", type=int, default=32000, help="MiniMax output sample rate.")
    parser.add_argument("--minimax-bitrate", type=int, default=128000, help="MiniMax MP3 bitrate.")
    return parser.parse_args(argv)


def main() -> None:
    args = parse_args()
    engine = build_engine(args)
    server = ThreadingHTTPServer((args.host, args.port), ExpressiveTtsHandler)
    server.tts_config = ServerConfig(engine=engine, default_voice=args.default_voice)  # type: ignore[attr-defined]

    print(f"AI Companion expressive TTS listening on http://{args.host}:{args.port}")
    print(f"Engine: {engine.name}")
    print(f"Default voice: {args.default_voice}")
    print("Health: /health")
    print("TTS:    /tts")
    server.serve_forever()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
