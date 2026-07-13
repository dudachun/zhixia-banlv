#!/usr/bin/env python3
"""Command-mode adapter from AI Companion expressive TTS JSON to IndexTTS2."""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path
from typing import Any, Dict, List


EMOTION_VECTOR_ORDER = ["happy", "angry", "sad", "afraid", "disgusted", "melancholic", "surprised", "calm"]

STYLE_EMOTION_VECTORS = {
    "natural_bright": [0.72, 0.0, 0.0, 0.0, 0.0, 0.0, 0.08, 0.2],
    "sweet_close": [0.5, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.5],
    "soft_slow": [0.0, 0.0, 0.58, 0.0, 0.0, 0.22, 0.0, 0.2],
    "soft_breath": [0.18, 0.0, 0.0, 0.08, 0.0, 0.0, 0.0, 0.74],
    "low_short": [0.0, 0.62, 0.08, 0.0, 0.0, 0.0, 0.0, 0.3],
    "natural_soft": [0.2, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.8],
}


def resolve_emotion_vector(request: Dict[str, Any]) -> List[float]:
    style = normalize_string(request.get("voiceStyle")) or "natural_soft"
    base = STYLE_EMOTION_VECTORS.get(style, STYLE_EMOTION_VECTORS["natural_soft"])
    intensity = clamp(parse_float(request.get("emotionIntensity"), 0.5), 0.0, 1.0)

    calm_index = EMOTION_VECTOR_ORDER.index("calm")
    vector = []
    for index, value in enumerate(base):
        if index == calm_index:
            vector.append(clamp(value + (1.0 - intensity) * 0.2, 0.0, 1.0))
        else:
            vector.append(clamp(value * (0.55 + intensity * 0.45), 0.0, 1.0))

    return vector


def build_indextts2_infer_options(request: Dict[str, Any], voice_prompt_wav: str) -> Dict[str, Any]:
    text = normalize_string(request.get("text"))
    if not text:
        raise ValueError("Input JSON field 'text' is required.")

    prompt = normalize_string(voice_prompt_wav) or normalize_string(request.get("promptWav")) or os.environ.get(
        "AI_COMPANION_HEROINE_PROMPT_WAV", ""
    ).strip()
    if not prompt:
        raise ValueError("IndexTTS2 requires --voice-prompt or AI_COMPANION_HEROINE_PROMPT_WAV.")

    style_prompt = normalize_string(request.get("stylePrompt"))
    options: Dict[str, Any] = {
        "spk_audio_prompt": prompt,
        "text": text,
        "verbose": True,
        "use_random": False,
    }

    if style_prompt:
        options.update(
            {
                "use_emo_text": True,
                "emo_text": style_prompt,
                "emo_alpha": resolve_emo_alpha(request),
            }
        )
    else:
        options["emo_vector"] = resolve_emotion_vector(request)

    return options


def resolve_emo_alpha(request: Dict[str, Any]) -> float:
    intensity = clamp(parse_float(request.get("emotionIntensity"), 0.5), 0.0, 1.0)
    return clamp(0.35 + intensity * 0.35, 0.35, 0.75)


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


def load_request(path: str) -> Dict[str, Any]:
    with open(path, "r", encoding="utf-8") as handle:
        payload = json.load(handle)
    if not isinstance(payload, dict):
        raise ValueError("Input JSON must be an object.")
    return payload


def add_repo_to_path(repo_path: str) -> None:
    if not repo_path:
        return

    repo = Path(repo_path).expanduser().resolve()
    sys.path.insert(0, str(repo))


def run_indextts2(args: argparse.Namespace) -> None:
    request = load_request(args.input)
    add_repo_to_path(args.repo)

    from indextts.infer_v2 import IndexTTS2

    tts = IndexTTS2(
        cfg_path=args.config,
        model_dir=args.model_dir,
        use_fp16=args.use_fp16,
        use_cuda_kernel=args.use_cuda_kernel,
        use_deepspeed=args.use_deepspeed,
    )
    options = build_indextts2_infer_options(request, args.voice_prompt)
    options["output_path"] = args.output
    tts.infer(**options)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run IndexTTS2 from an AI Companion expressive TTS JSON request.")
    parser.add_argument("--input", required=True, help="Input JSON path from command engine.")
    parser.add_argument("--output", required=True, help="Output WAV path required by command engine.")
    parser.add_argument("--repo", default=os.environ.get("INDEXTTS_REPO", ""), help="Path to a cloned index-tts repo.")
    parser.add_argument("--model-dir", default=os.environ.get("INDEXTTS_MODEL_DIR", "checkpoints"), help="IndexTTS2 model dir.")
    parser.add_argument("--config", default=os.environ.get("INDEXTTS_CONFIG", "checkpoints/config.yaml"), help="IndexTTS2 config path.")
    parser.add_argument("--voice-prompt", default="", help="Heroine speaker reference WAV.")
    parser.add_argument("--use-fp16", action="store_true", help="Enable FP16 inference when supported.")
    parser.add_argument("--use-cuda-kernel", action="store_true", help="Enable CUDA kernels when supported.")
    parser.add_argument("--use-deepspeed", action="store_true", help="Enable DeepSpeed when supported.")
    return parser.parse_args()


def main() -> None:
    run_indextts2(parse_args())


if __name__ == "__main__":
    main()
