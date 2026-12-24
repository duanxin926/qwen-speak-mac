#!/usr/bin/env bash
set -euo pipefail

# QwenSpeak one-click installer (Python MLX runtime + Swift 6 macOS app build)
# Pass --venv-only to only prepare ~/Library/Application Support/QwenSpeak/venv.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENV_DIR="${HOME}/Library/Application Support/QwenSpeak/venv"
FALLBACK_INDEX="https://mirrors.aliyun.com/pypi/simple"
VENV_ONLY=false

for arg in "$@"; do
  case "${arg}" in
    --venv-only) VENV_ONLY=true ;;
  esac
done

find_uv() {
  if command -v uv >/dev/null 2>&1; then
    command -v uv
  elif [[ -x "${HOME}/.local/bin/uv" ]]; then
    echo "${HOME}/.local/bin/uv"
  elif [[ -x "/opt/homebrew/bin/uv" ]]; then
    echo "/opt/homebrew/bin/uv"
  elif [[ -x "/usr/local/bin/uv" ]]; then
    echo "/usr/local/bin/uv"
  else
    return 1
  fi
}

UV_BIN="$(find_uv || true)"
if [[ -z "${UV_BIN}" ]]; then
  echo "Error: uv not found. Install it first: curl -LsSf https://astral.sh/uv/install.sh | sh" >&2
  exit 1
fi

mkdir -p "$(dirname "${VENV_DIR}")"

if [[ ! -x "${VENV_DIR}/bin/python" ]]; then
  echo "[QwenSpeak] Creating Python 3.12 virtual environment at: ${VENV_DIR}"
  "${UV_BIN}" venv --python 3.12 "${VENV_DIR}"
fi

echo "[QwenSpeak] Installing mlx-audio and modelscope..."
if [[ -n "${QWENSPEAK_PYPI_INDEX:-}" ]]; then
  "${UV_BIN}" pip install \
    --python "${VENV_DIR}/bin/python" \
    --default-index "${QWENSPEAK_PYPI_INDEX}" \
    mlx-audio modelscope
else
  if ! "${UV_BIN}" pip install \
    --python "${VENV_DIR}/bin/python" \
    mlx-audio modelscope; then
    echo "[QwenSpeak] Default PyPI failed; retrying with Aliyun mirror..."
    "${UV_BIN}" pip install \
      --python "${VENV_DIR}/bin/python" \
      --default-index "${FALLBACK_INDEX}" \
      mlx-audio modelscope
  fi
fi

echo "[QwenSpeak] Verifying Python MLX runtime..."
"${VENV_DIR}/bin/python" -c "import mlx.core, mlx_audio, modelscope, numpy; print('OK:', mlx_audio.__file__)"
echo "[QwenSpeak] Python MLX runtime ready."

if [[ "${VENV_ONLY}" == "false" ]]; then
  bash "${SCRIPT_DIR}/build_app.sh" /Applications
fi
