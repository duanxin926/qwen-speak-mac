#!/usr/bin/env bash
set -euo pipefail

# QwenSpeak Python MLX runtime installer
# Uses Aliyun PyPI mirror to avoid TLS EOF issues without a system proxy.

VENV_DIR="${HOME}/Library/Application Support/QwenSpeak/venv"
ALIYUN_INDEX="https://mirrors.aliyun.com/pypi/simple"

find_uv() {
  if [[ -x "/Users/duanxin/.local/bin/uv" ]]; then
    echo "/Users/duanxin/.local/bin/uv"
  elif [[ -x "${HOME}/.local/bin/uv" ]]; then
    echo "${HOME}/.local/bin/uv"
  elif command -v uv >/dev/null 2>&1; then
    command -v uv
  elif [[ -x "/opt/homebrew/bin/uv" ]]; then
    echo "/opt/homebrew/bin/uv"
  else
    return 1
  fi
}

UV_BIN="$(find_uv || true)"
if [[ -z "${UV_BIN}" ]]; then
  echo "Error: uv not found. Please install uv first (https://docs.astral.sh/uv/)." >&2
  exit 1
fi

mkdir -p "$(dirname "${VENV_DIR}")"

if [[ ! -x "${VENV_DIR}/bin/python" ]]; then
  echo "[QwenSpeak] Creating Python 3.12 virtual environment at: ${VENV_DIR}"
  "${UV_BIN}" venv --python 3.12 "${VENV_DIR}"
fi

echo "[QwenSpeak] Installing mlx-audio and modelscope via Aliyun PyPI mirror..."
"${UV_BIN}" pip install \
  --python "${VENV_DIR}/bin/python" \
  --default-index "${ALIYUN_INDEX}" \
  mlx-audio modelscope

echo "[QwenSpeak] Verifying runtime..."
"${VENV_DIR}/bin/python" -c "import mlx.core, mlx_audio, modelscope, numpy; print('OK:', mlx_audio.__file__)"
echo "[QwenSpeak] Python MLX runtime ready."
