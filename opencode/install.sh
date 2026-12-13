#!/usr/bin/env bash
# Install the android-reverse-engineering skills for opencode.
#
#   bash opencode/install.sh              # global install, for all projects
#   bash opencode/install.sh --project    # current project only
#   bash opencode/install.sh --dest DIR   # into DIR (skills go to DIR/skills)
#
# See opencode/README.md. The work is done by tools/install-skills.sh, shared by
# every supported agent. Windows: opencode\install.ps1.
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tools/install-skills.sh" --target opencode "$@"
