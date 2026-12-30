#!/bin/bash
# Makes Daybook.xcodeproj from project.yml (installs XcodeGen with Homebrew if needed).
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate --quiet
