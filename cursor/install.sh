#!/usr/bin/env bash
# Install the android-reverse-engineering skills for cursor.
#
#   bash cursor/install.sh              # global install, for all projects
#   bash cursor/install.sh --project    # current project only
#   bash cursor/install.sh --dest DIR   # into DIR (skills go to DIR/skills)
#
# See cursor/README.md. The work is done by tools/install-skills.sh, shared by
# every supported agent. Windows: cursor\install.ps1.
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tools/install-skills.sh" --target cursor "$@"
