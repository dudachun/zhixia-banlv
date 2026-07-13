#!/usr/bin/env python3
"""Batch-generate heroine voice evaluation clips from the expressive TTS backend."""

from __future__ import annotations

import argparse
import csv
import json
import re
import time
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path
from typing import Any, Dict, Iterable, List


DEFAULT_CASES = "DevTools/ExpressiveTts/voice_eval_cases.json"
DEFAULT_ENDPOINT = "http://127.0.0.1:7860/tts"
DEFAULT_OUTPUT_DIR = "Diagnostics/VoiceEval"
DEFAULT_VOICE = "xiaolian_default"


def load_eval_cases(path: str) -> List[Dict[str, Any]]:
    with open(path, "r", encoding="utf-8") as handle:
        cases = json.load(handle)

    if not isinstance(cases, list):
        raise ValueError("Voice evaluation cases must be a JSON array.")

    normalized: List[Dict[str, Any]] = []
    for index, item in enumerate(cases):
        if not isinstance(item, dict):
            raise ValueError(f"Voice evaluation case #{index + 1} must be an object.")

        required_fields = ("id", "text", "emotionState", "voiceStyle", "emotionIntensity")
        for field in required_fields:
            if field not in item or str(item[field]).strip() == "":
                raise ValueError(f"Voice evaluation case #{index + 1} is missing '{field}'.")

        normalized.append(dict(item))

    return normalized


def build_payload(case: Dict[str, Any], voice: str) -> Dict[str, Any]:
    return {
        "text": str(case["text"]).strip(),
        "voice": voice,
        "emotion": str(case.get("emotion", case.get("emotionState", "neutral"))).strip(),
        "emotionState": str(case.get("emotionState", "Neutral")).strip(),
        "emotionIntensity": float(case.get("emotionIntensity", 0.5)),
        "voiceStyle": str(case.get("voiceStyle", "natural_soft")).strip(),
        "stylePrompt": str(case.get("stylePrompt", "")).strip(),
        "speed": float(case.get("speed", 1.0)),
        "volume": float(case.get("volume", 1.0)),
        "motion": str(case.get("motion", "idle_soft")).strip(),
        "face": str(case.get("face", "neutral_soft")).strip(),
        "gaze": str(case.get("gaze", "look_at_user")).strip(),
    }


def post_tts(endpoint: str, payload: Dict[str, Any], timeout: int) -> bytes:
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    request = urllib.request.Request(
        endpoint,
        data=body,
        method="POST",
        headers={"Content-Type": "application/json; charset=utf-8"},
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        data = response.read()
        content_type = response.headers.get("Content-Type", "")
        if not data.startswith(b"RIFF") or data[8:12] != b"WAVE":
            raise ValueError(f"Response was not WAV audio. Content-Type: {content_type}")
        return data


def slugify_case_id(case_id: str) -> str:
    slug = re.sub(r"[^A-Za-z0-9_-]+", "_", case_id.strip()).strip("_").lower()
    return slug or "case"


def run_batch(
    cases: Iterable[Dict[str, Any]],
    endpoint: str,
    output_dir: Path,
    voice: str,
    timeout: int,
    limit: int,
    dry_run: bool,
) -> List[Dict[str, Any]]:
    output_dir.mkdir(parents=True, exist_ok=True)
    records: List[Dict[str, Any]] = []
    selected_cases = list(cases)[:limit] if limit > 0 else list(cases)

    for index, case in enumerate(selected_cases, start=1):
        payload = build_payload(case, voice)
        file_name = f"{index:02d}_{slugify_case_id(str(case['id']))}_{payload['voiceStyle']}.wav"
        wav_path = output_dir / file_name
        started_at = time.monotonic()
        status = "dry_run" if dry_run else "ok"
        notes = ""

        try:
            if not dry_run:
                wav_bytes = post_tts(endpoint, payload, timeout)
                wav_path.write_bytes(wav_bytes)
        except Exception as exception:
            status = "failed"
            notes = str(exception)

        elapsed_ms = int((time.monotonic() - started_at) * 1000)
        records.append(
            {
                "id": case["id"],
                "category": case.get("category", ""),
                "text": payload["text"],
                "emotionState": payload["emotionState"],
                "emotionIntensity": payload["emotionIntensity"],
                "voiceStyle": payload["voiceStyle"],
                "stylePrompt": payload["stylePrompt"],
                "wavPath": str(wav_path if not dry_run else ""),
                "status": status,
                "elapsedMs": elapsed_ms,
                "notes": notes,
            }
        )

    return records


def write_manifest(output_dir: Path, records: List[Dict[str, Any]], endpoint: str) -> Path:
    manifest_path = output_dir / "manifest.json"
    manifest = {
        "createdAt": datetime.now().isoformat(timespec="seconds"),
        "endpoint": endpoint,
        "records": records,
    }
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    return manifest_path


def render_review_sheet(output_dir: Path, records: List[Dict[str, Any]]) -> Path:
    review_path = output_dir / "review_sheet.csv"
    fieldnames = [
        "id",
        "category",
        "voiceStyle",
        "emotionState",
        "text",
        "wavPath",
        "naturalness_1_5",
        "emotion_match_1_5",
        "girlfriend_feel_1_5",
        "notes",
    ]
    with review_path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fieldnames)
        writer.writeheader()
        for record in records:
            writer.writerow(
                {
                    "id": record.get("id", ""),
                    "category": record.get("category", ""),
                    "voiceStyle": record.get("voiceStyle", ""),
                    "emotionState": record.get("emotionState", ""),
                    "text": record.get("text", ""),
                    "wavPath": record.get("wavPath", ""),
                    "naturalness_1_5": "",
                    "emotion_match_1_5": "",
                    "girlfriend_feel_1_5": "",
                    "notes": record.get("notes", ""),
                }
            )

    return review_path


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate heroine voice evaluation WAVs from the expressive TTS backend.")
    parser.add_argument("--cases", default=DEFAULT_CASES, help="Voice evaluation case JSON path.")
    parser.add_argument("--endpoint", default=DEFAULT_ENDPOINT, help="Expressive TTS /tts endpoint.")
    parser.add_argument("--out-dir", default=DEFAULT_OUTPUT_DIR, help="Directory for WAVs and review files.")
    parser.add_argument("--voice", default=DEFAULT_VOICE, help="Voice id to send to the backend.")
    parser.add_argument("--timeout", type=int, default=120, help="Per-request timeout in seconds.")
    parser.add_argument("--limit", type=int, default=0, help="Limit number of cases for smoke tests. 0 means all.")
    parser.add_argument("--dry-run", action="store_true", help="Write manifest/review files without calling TTS.")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    output_dir = Path(args.out_dir)
    cases = load_eval_cases(args.cases)
    records = run_batch(
        cases=cases,
        endpoint=args.endpoint,
        output_dir=output_dir,
        voice=args.voice,
        timeout=args.timeout,
        limit=args.limit,
        dry_run=args.dry_run,
    )
    manifest_path = write_manifest(output_dir, records, args.endpoint)
    review_path = render_review_sheet(output_dir, records)
    ok_count = sum(1 for record in records if record["status"] in ("ok", "dry_run"))
    failed_count = sum(1 for record in records if record["status"] == "failed")
    print(f"Generated voice evaluation batch: ok={ok_count}, failed={failed_count}")
    print(f"Manifest: {manifest_path}")
    print(f"Review sheet: {review_path}")


if __name__ == "__main__":
    main()
