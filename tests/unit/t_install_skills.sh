#!/usr/bin/env bash
# t_install_skills.sh -- the skill installers of the other coding agents
# (opencode/install.sh, cursor/install.sh -> tools/install-skills.sh): every skill of the
# plugin lands in a temporary directory, ${CLAUDE_PLUGIN_ROOT} references become relative
# (../<skill>/ for another skill), the opencode permission rules name one script each with
# no wildcard in the path, Cursor gets skills only, and nothing needs `sed -i` (macOS).
# The checks live in tests/test-install-skills.sh, which also runs on its own.
set -uo pipefail
exec bash "$(cd "$(dirname "$0")/.." && pwd)/test-install-skills.sh"
