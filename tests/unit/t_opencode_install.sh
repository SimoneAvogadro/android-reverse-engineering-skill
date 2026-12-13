#!/usr/bin/env bash
# t_opencode_install.sh -- the opencode installer (opencode/install.sh): every skill of the
# plugin and every command land in a temporary config directory, ${CLAUDE_PLUGIN_ROOT}
# references become relative (../<skill>/ for another skill), the printed permission rules
# name one script each with no wildcard in the path, and nothing needs `sed -i` (macOS).
# The checks live in tests/test-opencode-install.sh, which also runs on its own.
set -uo pipefail
exec bash "$(cd "$(dirname "$0")/.." && pwd)/test-opencode-install.sh"
