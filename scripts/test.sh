#!/bin/bash
# Unit tests for the shared logic (speech gate, batching, chunk names, battery report).
# Runs anywhere Swift does, Linux included.
set -euo pipefail
cd "$(dirname "$0")/../Core"
swift test
