#!/usr/bin/env python3
"""Command-mode adapter from AI Companion expressive TTS JSON to CosyVoice."""

from __future__ import annotations

import argparse
import array
import json
import os
import wave
import sys
from pathlib import Path
from typing import Any, Dict, List


def build_cosyvoice_instruction(request: Dict[str, Any]) -> str:
    style_prompt = normalize_string(request.get("stylePrompt"))
    voice_style = normalize_string(request.get("voiceStyle"))
    emotion_state = normalize_string(request.get("emotionState"))

    details: List[str] = []
    if style_prompt:
        details.append(style_prompt)
    if emotion_state:
        details.append(f"情绪状态：{emotion_state}")
    if voice_style:
        details.append(f"语音风格：{voice_style}")

    if not details:
        details.append("自然柔和，像真人聊天，保留细微停顿，不要机械朗读。")

    return "You are a helpful assistant.\n" + "；".join(details) + "<|endofprompt|>"


def resolve_cosyvoice_mode(request: Dict[str, Any], explicit_mode: str, model_dir: str = "") -> str:
    if explicit_mode != "auto":
        return explicit_mode

    if normalize_string(request.get("promptWav")) or os.environ.get("AI_COMPANION_HEROINE_PROMPT_WAV"):
        return "instruct2"

    if Path(model_dir).expanduser().joinpath("cosyvoice3.yaml").exists() or "cosyvoice3" in model_dir.lower():
        return "instruct2"

    if "instruct" in model_dir.lower():
        return "instruct"

    return "sft"


def normalize_string(value: Any) -> str:
    if value is None:
        return ""

    return str(value).strip()


def load_request(path: str) -> Dict[str, Any]:
    with open(path, "r", encoding="utf-8") as handle:
        payload = json.load(handle)
    if not isinstance(payload, dict):
        raise ValueError("Input JSON must be an object.")
    return payload


def resolve_prompt_wav(request: Dict[str, Any], cli_prompt_wav: str) -> str:
    return (
        normalize_string(cli_prompt_wav)
        or normalize_string(request.get("promptWav"))
        or os.environ.get("AI_COMPANION_HEROINE_PROMPT_WAV", "").strip()
    )


def resolve_prompt_text(request: Dict[str, Any], cli_prompt_text: str) -> str:
    return (
        normalize_string(cli_prompt_text)
        or normalize_string(request.get("promptText"))
        or os.environ.get("AI_COMPANION_HEROINE_PROMPT_TEXT", "").strip()
        or "希望你以后能够做的比我还好呦。"
    )


def resolve_speaker(request: Dict[str, Any], cli_speaker: str) -> str:
    return normalize_string(cli_speaker) or normalize_string(request.get("speaker")) or "中文女"


def resolve_speed(request: Dict[str, Any]) -> float:
    try:
        speed = float(request.get("speed", 1.0))
    except (TypeError, ValueError):
        return 1.0

    return min(max(speed, 0.5), 1.5)


def add_repo_to_path(repo_path: str) -> None:
    if not repo_path:
        return

    repo = Path(repo_path).expanduser().resolve()
    sys.path.insert(0, str(repo))
    sys.path.insert(0, str(repo / "third_party" / "Matcha-TTS"))


def write_cosyvoice_output(model: Any, chunks: Any, output_path: str) -> None:
    import torch

    audio_chunks = [chunk["tts_speech"] for chunk in chunks if "tts_speech" in chunk]
    if not audio_chunks:
        raise RuntimeError("CosyVoice did not return audio chunks.")

    if len(audio_chunks) == 1:
        audio = audio_chunks[0]
    else:
        audio = torch.cat(audio_chunks, dim=1)

    write_pcm16_wav(output_path, audio, model.sample_rate)


def write_pcm16_wav(output_path: str, audio: Any, sample_rate: int) -> None:
    if hasattr(audio, "detach"):
        values = audio.detach().cpu().flatten().tolist()
    elif hasattr(audio, "flatten"):
        values = audio.flatten().tolist()
    else:
        values = list(audio)

    pcm = array.array("h")
    for value in values:
        sample = max(-1.0, min(1.0, float(value)))
        pcm.append(int(sample * 32767.0))

    with wave.open(output_path, "wb") as wav_file:
        wav_file.setnchannels(1)
        wav_file.setsampwidth(2)
        wav_file.setframerate(sample_rate)
        wav_file.writeframes(pcm.tobytes())


def run_cosyvoice(args: argparse.Namespace) -> None:
    request = load_request(args.input)
    text = normalize_string(request.get("text"))
    if not text:
        raise ValueError("Input JSON field 'text' is required.")

    add_repo_to_path(args.repo)
    mode = resolve_cosyvoice_mode(request, args.mode, args.model_dir)
    speed = resolve_speed(request)
    prompt_wav = resolve_prompt_wav(request, args.prompt_wav)
    if mode in ("zero_shot", "instruct2") and not prompt_wav:
        raise ValueError(f"{mode} mode requires --prompt-wav or AI_COMPANION_HEROINE_PROMPT_WAV.")

    from cosyvoice.cli.cosyvoice import AutoModel

    model = AutoModel(model_dir=args.model_dir)

    if mode == "zero_shot":
        chunks = model.inference_zero_shot(
            text,
            resolve_prompt_text(request, args.prompt_text),
            prompt_wav,
            stream=False,
            speed=speed,
        )
    elif mode == "instruct2":
        chunks = model.inference_instruct2(
            text,
            build_cosyvoice_instruction(request),
            prompt_wav,
            stream=False,
            speed=speed,
        )
    elif mode == "instruct":
        chunks = model.inference_instruct(
            text,
            resolve_speaker(request, args.speaker),
            build_cosyvoice_instruction(request),
            stream=False,
            speed=speed,
        )
    elif mode == "sft":
        chunks = model.inference_sft(text, resolve_speaker(request, args.speaker), stream=False, speed=speed)
    else:
        raise ValueError(f"Unsupported CosyVoice mode: {mode}")

    write_cosyvoice_output(model, chunks, args.output)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run CosyVoice from an AI Companion expressive TTS JSON request.")
    parser.add_argument("--input", required=True, help="Input JSON path from command engine.")
    parser.add_argument("--output", required=True, help="Output WAV path required by command engine.")
    parser.add_argument("--repo", default=os.environ.get("COSYVOICE_REPO", ""), help="Path to a cloned CosyVoice repo.")
    parser.add_argument(
        "--model-dir",
        default=os.environ.get("COSYVOICE_MODEL_DIR", "pretrained_models/Fun-CosyVoice3-0.5B"),
        help="CosyVoice model directory.",
    )
    parser.add_argument("--mode", choices=("auto", "zero_shot", "instruct2", "instruct", "sft"), default="auto")
    parser.add_argument("--prompt-wav", default="", help="Heroine reference voice WAV.")
    parser.add_argument("--prompt-text", default="", help="Transcript of the prompt WAV.")
    parser.add_argument("--speaker", default="", help="SFT speaker name, such as 中文女.")
    return parser.parse_args()


def main() -> None:
    run_cosyvoice(parse_args())


if __name__ == "__main__":
    main()
