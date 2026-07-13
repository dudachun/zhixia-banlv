#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="${AI_COMPANION_COSYVOICE_ROOT:-$HOME/AICompanionModels/CosyVoice}"
REPO_DIR="$ROOT_DIR/CosyVoice"
VENV_DIR="$ROOT_DIR/.venv"
PYTHON_VERSION="${AI_COMPANION_COSYVOICE_PYTHON:-3.10}"
MODEL_REPO="${AI_COMPANION_COSYVOICE_MODEL_REPO:-FunAudioLLM/Fun-CosyVoice3-0.5B-2512}"
MODEL_DIR="${AI_COMPANION_COSYVOICE_MODEL_DIR:-$REPO_DIR/pretrained_models/Fun-CosyVoice3-0.5B}"
MODEL_SOURCE="${AI_COMPANION_COSYVOICE_MODEL_SOURCE:-auto}"
SKIP_DEPS=0
SKIP_MODEL=0

download_github_zip() {
  local url="$1"
  local destination="$2"
  local top_level_name="$3"
  local temp_dir
  temp_dir="$(mktemp -d)"
  curl -L "$url" -o "$temp_dir/source.zip"
  python3 -m zipfile -e "$temp_dir/source.zip" "$temp_dir"
  rm -rf "$destination"
  mkdir -p "$(dirname "$destination")"
  mv "$temp_dir/$top_level_name" "$destination"
  rm -rf "$temp_dir"
}

download_model_modelscope() {
  "$VENV_DIR/bin/python" -m pip install "modelscope>=1.20.0"
  "$VENV_DIR/bin/python" - <<PY
from modelscope import snapshot_download
snapshot_download("$MODEL_REPO", local_dir="$MODEL_DIR")
PY
}

download_model_huggingface() {
  "$VENV_DIR/bin/python" -m pip install "huggingface_hub>=0.23.0"
  "$VENV_DIR/bin/python" - <<PY
from huggingface_hub import snapshot_download
snapshot_download("$MODEL_REPO", local_dir="$MODEL_DIR")
PY
}

for arg in "$@"; do
  case "$arg" in
    --skip-deps)
      SKIP_DEPS=1
      ;;
    --skip-model)
      SKIP_MODEL=1
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      echo "Usage: $0 [--skip-deps] [--skip-model]" >&2
      exit 2
      ;;
  esac
done

if ! command -v uv >/dev/null 2>&1; then
  echo "uv is required. Install uv first, or add it to PATH." >&2
  exit 1
fi

mkdir -p "$ROOT_DIR"

if [ -d "$REPO_DIR/cosyvoice" ]; then
  echo "CosyVoice source already exists at $REPO_DIR"
elif [ ! -d "$REPO_DIR/.git" ]; then
  if ! git clone --depth 1 --recursive --shallow-submodules https://github.com/FunAudioLLM/CosyVoice.git "$REPO_DIR"; then
    echo "Git clone failed. Falling back to GitHub zip downloads."
    download_github_zip "https://codeload.github.com/FunAudioLLM/CosyVoice/zip/refs/heads/main" "$REPO_DIR" "CosyVoice-main"
    download_github_zip "https://codeload.github.com/shivammehta25/Matcha-TTS/zip/refs/heads/main" "$REPO_DIR/third_party/Matcha-TTS" "Matcha-TTS-main"
  fi
else
  git -C "$REPO_DIR" submodule update --init --recursive
fi

uv python install "$PYTHON_VERSION"
if [ -x "$VENV_DIR/bin/python" ]; then
  echo "Using existing virtual environment at $VENV_DIR"
else
  uv venv --python "$PYTHON_VERSION" "$VENV_DIR"
fi

if [ "$SKIP_DEPS" -eq 0 ]; then
  "$VENV_DIR/bin/python" -m ensurepip --upgrade
  "$VENV_DIR/bin/python" -m pip install --upgrade pip "setuptools<81" wheel
  "$VENV_DIR/bin/python" -m pip install "numpy==1.26.4" "Cython>=3.0.0"
  "$VENV_DIR/bin/python" -m pip install --no-build-isolation -r "$REPO_DIR/requirements.txt"
fi

if [ "$SKIP_MODEL" -eq 0 ]; then
  case "$MODEL_SOURCE" in
    modelscope)
      download_model_modelscope
      ;;
    huggingface)
      download_model_huggingface
      ;;
    auto)
      if ! download_model_modelscope; then
        echo "ModelScope download failed. Falling back to Hugging Face."
        download_model_huggingface
      fi
      ;;
    *)
      echo "Unknown AI_COMPANION_COSYVOICE_MODEL_SOURCE: $MODEL_SOURCE" >&2
      echo "Use auto, modelscope, or huggingface." >&2
      exit 2
      ;;
  esac
fi

cat <<EOF
CosyVoice environment prepared.

Repo:
  $REPO_DIR

Python:
  $VENV_DIR/bin/python

Model:
  $MODEL_DIR

Example command:
  $VENV_DIR/bin/python DevTools/ExpressiveTts/aicompanion_expressive_tts_server.py \\
    --host 0.0.0.0 \\
    --port 7861 \\
    --engine cosyvoice \\
    --cosyvoice-repo "$REPO_DIR" \\
    --cosyvoice-model-dir "$MODEL_DIR" \\
    --cosyvoice-mode instruct2
EOF
