#!/usr/bin/env bash
# Set up the Daybook pipeline on macOS or Linux (CPU; Apple Silicon works too).
# Usage: pipeline/scripts/setup.sh [--test]
set -euo pipefail
PIPELINE="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(dirname "$PIPELINE")"
VENV="$REPO/.venv"

if command -v uv >/dev/null; then
  [ -x "$VENV/bin/python" ] || uv venv --python 3.12 "$VENV"
  PIP=(uv pip install --python "$VENV/bin/python")
else
  [ -x "$VENV/bin/python" ] || python3.12 -m venv "$VENV"
  PIP=("$VENV/bin/python" -m pip install)
fi
"${PIP[@]}" -r "$PIPELINE/requirements.in"
"${PIP[@]}" --no-deps -e "$PIPELINE"

command -v ffmpeg >/dev/null || echo "ffmpeg missing: brew install ffmpeg  (or apt-get install ffmpeg)"
mkdir -p "${DAYBOOK_HOME:-$HOME/Daybook}"
"$VENV/bin/python" -m daybook doctor || true
if [ "${1:-}" = "--test" ]; then
  (cd "$PIPELINE" && "$VENV/bin/python" -m pytest -q)
fi
