#!/usr/bin/env bash
#
# Install the android-reverse-engineering skill and /decompile command for opencode.
#
# opencode discovers skills in:
#   ~/.config/opencode/skills/<id>/   (global)   or   .opencode/skills/<id>/   (project)
# and commands in:
#   ~/.config/opencode/commands/      (global)   or   .opencode/commands/     (project)
#
# The Claude Code plugin references its files through the ${CLAUDE_PLUGIN_ROOT}
# variable, which only exists inside Claude Code plugins. opencode resolves
# paths written in a SKILL.md relative to the directory containing that
# SKILL.md, so this script copies the skill and rewrites those references to
# relative paths. The source skill in this repository is never modified.
#
# Usage:
#   bash opencode/install.sh              # global install (~/.config/opencode)
#   bash opencode/install.sh --project    # install into ./.opencode of the cwd
#
# Windows (PowerShell 5.1+): use opencode/install.ps1, which does the same.
# Works with GNU and BSD userlands (Linux, macOS): no `sed -i`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SKILL_SRC="$REPO_ROOT/plugins/android-reverse-engineering/skills/android-reverse-engineering"
COMMAND_SRC="$SCRIPT_DIR/command/decompile.md"
SKILL_ID="android-reverse-engineering"

SCOPE="global"
if [[ "${1:-}" == "--project" ]]; then
  SCOPE="project"
elif [[ -n "${1:-}" ]]; then
  echo "Unknown option: $1 (supported: --project)" >&2
  exit 1
fi

if [[ "$SCOPE" == "global" ]]; then
  DEST_BASE="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
else
  DEST_BASE=".opencode"
fi
DEST_SKILL="$DEST_BASE/skills/$SKILL_ID"
DEST_CMD="$DEST_BASE/commands/decompile.md"

[[ -f "$SKILL_SRC/SKILL.md" ]] || { echo "ERROR: SKILL.md not found at $SKILL_SRC" >&2; exit 1; }
[[ -f "$COMMAND_SRC" ]] || { echo "ERROR: command template not found at $COMMAND_SRC" >&2; exit 1; }

# Clean reinstall so files removed upstream do not linger.
rm -rf "$DEST_SKILL"
mkdir -p "$DEST_SKILL" "$(dirname "$DEST_CMD")"
cp -R "$SKILL_SRC/." "$DEST_SKILL/"
cp "$COMMAND_SRC" "$DEST_CMD"

# Rewrite ${CLAUDE_PLUGIN_ROOT}/skills/android-reverse-engineering/<rest>
# to the relative path <rest> (resolved against the SKILL.md directory by opencode).
# No `sed -i`: its syntax differs between GNU sed and the BSD sed of macOS.
while IFS= read -r -d '' md; do
  sed 's|\${CLAUDE_PLUGIN_ROOT}/skills/android-reverse-engineering/||g' "$md" > "$md.tmp"
  mv "$md.tmp" "$md"
done < <(find "$DEST_SKILL" -type f -name '*.md' -print0)

# Make the relative-path convention explicit for the agent, right after the
# YAML frontmatter.
NOTE='> **Paths in this document are relative to the directory containing this SKILL.md.** Resolve `scripts/...` and `references/...` against the skill base directory before running them.'
awk -v note="$NOTE" '
  /^---[[:space:]]*$/ { n++; print; if (n == 2) { print ""; print note; print "" } next }
  { print }
' "$DEST_SKILL/SKILL.md" > "$DEST_SKILL/SKILL.md.tmp" && mv "$DEST_SKILL/SKILL.md.tmp" "$DEST_SKILL/SKILL.md"

if grep -rq 'CLAUDE_PLUGIN_ROOT' "$DEST_SKILL"; then
  echo "ERROR: some CLAUDE_PLUGIN_ROOT references were not rewritten:" >&2
  grep -rn 'CLAUDE_PLUGIN_ROOT' "$DEST_SKILL" >&2
  exit 1
fi

echo "Skill   installed -> $DEST_SKILL"
echo "Command installed -> $DEST_CMD"
echo
echo "Verification:"
echo "  1. Start opencode in any project directory"
echo "  2. Run /decompile <path-to.apk> — or just ask to decompile an APK"
echo "     (the skill is auto-advertised via its description)"
echo
# Optional permission rules. One rule per script, with its full path: no
# wildcard in the command or in the path, so a rule cannot match any other
# command. install-dep.sh is left out on purpose: it downloads and installs
# software, so opencode keeps asking before it runs.
ALLOW_SCRIPTS=(
  check-deps.sh
  fingerprint.sh
  decompile.sh
  find-api-calls.sh
  recover-kotlin-names.sh
  lookup-name.sh
  asc-query.sh
)
CONFIG_BASE="$(cd "$DEST_BASE" && pwd)"
SCRIPTS_ABS="$CONFIG_BASE/skills/$SKILL_ID/scripts"
json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

echo "Optional: to let opencode run the skill's read-only scripts without a"
echo "confirmation prompt, add these rules to your opencode.json/c (see"
echo "opencode/README.md). Each rule names one script by its full path."
echo "install-dep.sh is not listed: installing software keeps asking."
echo '{'
echo '  "$schema": "https://opencode.ai/config.json",'
echo '  "permissions": ['
echo "    { \"action\": \"skill\", \"resource\": \"$SKILL_ID\", \"effect\": \"allow\" },"
for name in "${ALLOW_SCRIPTS[@]}"; do
  [[ -f "$SCRIPTS_ABS/$name" ]] || continue
  cmd="bash $(json_escape "$SCRIPTS_ABS/$name")"
  # check-deps.sh takes no arguments; the others take the files to work on.
  [[ "$name" == "check-deps.sh" ]] || cmd="$cmd *"
  echo "    { \"action\": \"shell\", \"resource\": \"$cmd\", \"effect\": \"allow\" },"
done
echo "    { \"action\": \"read\", \"resource\": \"$(json_escape "$CONFIG_BASE/skills/$SKILL_ID")/*\", \"effect\": \"allow\" }"
echo '  ]'
echo '}'
