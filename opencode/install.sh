#!/usr/bin/env bash
#
# Install the plugin's skills and slash commands for opencode:
#   skills    android-reverse-engineering, tracker-analysis, ad-analysis, sdk-neutralizer
#             (every directory of plugins/android-reverse-engineering/skills with a SKILL.md)
#   commands  /decompile, /find-trackers, /find-ads, /neutralize (opencode/command/*.md)
#
# opencode discovers skills in:
#   ~/.config/opencode/skills/<id>/   (global)   or   .opencode/skills/<id>/   (project)
# and commands in:
#   ~/.config/opencode/commands/      (global)   or   .opencode/commands/     (project)
#
# The Claude Code plugin references its files through the ${CLAUDE_PLUGIN_ROOT}
# variable, which only exists inside Claude Code plugins. opencode resolves
# paths written in a SKILL.md relative to the directory containing that
# SKILL.md, so this script copies the skills and rewrites those references to
# relative paths: a skill's own files become scripts/..., references/...; the
# files of another skill become ../<skill>/... The skills are always installed
# together, side by side, because their scripts call each other that way
# (find-ads.sh runs ../../sdk-neutralizer/scripts/sdk-audit.sh, and so on).
# The source skills in this repository are never modified.
#
# Usage:
#   bash opencode/install.sh              # global install (~/.config/opencode)
#   bash opencode/install.sh --project    # install into ./.opencode of the cwd
#
# Windows (PowerShell 5.1+): use opencode/install.ps1, which does the same.
# Works with GNU and BSD userlands (Linux, macOS) and bash 3.2: no `sed -i`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SKILLS_SRC="$REPO_ROOT/plugins/android-reverse-engineering/skills"
COMMANDS_SRC="$SCRIPT_DIR/command"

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

SKILL_IDS=()
for dir in "$SKILLS_SRC"/*/; do
  [[ -f "${dir}SKILL.md" ]] || continue
  SKILL_IDS+=("$(basename "$dir")")
done
[[ ${#SKILL_IDS[@]} -gt 0 ]] || { echo "ERROR: no skill (SKILL.md) found under $SKILLS_SRC" >&2; exit 1; }

COMMAND_FILES=()
for file in "$COMMANDS_SRC"/*.md; do
  [[ -f "$file" ]] || continue
  COMMAND_FILES+=("$file")
done
[[ ${#COMMAND_FILES[@]} -gt 0 ]] || { echo "ERROR: no command template found under $COMMANDS_SRC" >&2; exit 1; }

# Make the relative-path convention explicit for the agent, right after the
# YAML frontmatter. Same text as install.ps1.
NOTE='> **Paths in this document are relative to the directory containing this SKILL.md.** Resolve `scripts/...` and `references/...` against the skill base directory before running them. A path that starts with `../<skill>/` points to another skill of the same set, installed next to this one.'

mkdir -p "$DEST_BASE/skills" "$DEST_BASE/commands"

for id in "${SKILL_IDS[@]}"; do
  dest="$DEST_BASE/skills/$id"
  # Clean reinstall so files removed upstream do not linger.
  rm -rf "$dest"
  mkdir -p "$dest"
  cp -R "$SKILLS_SRC/$id/." "$dest/"
  # Python caches of a development checkout are not part of the skill.
  find "$dest" -type d -name '__pycache__' -prune -exec rm -rf {} +

  # ${CLAUDE_PLUGIN_ROOT}/skills/<this skill>/<rest>  ->  <rest>
  # ${CLAUDE_PLUGIN_ROOT}/skills/<other skill>/<rest> ->  ../<other skill>/<rest>
  # The same for the <plugin-root>\skills\... form of the Windows examples.
  # No `sed -i`: its syntax differs between GNU sed and the BSD sed of macOS.
  while IFS= read -r -d '' md; do
    sed -e "s|\${CLAUDE_PLUGIN_ROOT}/skills/$id/||g" \
        -e 's|${CLAUDE_PLUGIN_ROOT}/skills/|../|g' \
        -e "s|<plugin-root>\\\\skills\\\\$id\\\\||g" \
        -e 's|<plugin-root>\\skills\\|..\\|g' \
        "$md" > "$md.tmp"
    mv "$md.tmp" "$md"
  done < <(find "$dest" -type f -name '*.md' -print0)

  awk -v note="$NOTE" '
    /^---[[:space:]]*$/ { n++; print; if (n == 2) { print ""; print note; print "" } next }
    { print }
  ' "$dest/SKILL.md" > "$dest/SKILL.md.tmp" && mv "$dest/SKILL.md.tmp" "$dest/SKILL.md"

  if grep -rq 'CLAUDE_PLUGIN_ROOT' "$dest"; then
    echo "ERROR: some CLAUDE_PLUGIN_ROOT references were not rewritten:" >&2
    grep -rn 'CLAUDE_PLUGIN_ROOT' "$dest" >&2
    exit 1
  fi
  echo "Skill   installed -> $dest"
done

for file in "${COMMAND_FILES[@]}"; do
  cp "$file" "$DEST_BASE/commands/$(basename "$file")"
  echo "Command installed -> $DEST_BASE/commands/$(basename "$file")"
done

echo
echo "Verification:"
echo "  1. Start opencode in any project directory"
echo "  2. Run /decompile <path-to.apk> — or just ask to decompile an APK"
echo "     (the skills are auto-advertised via their descriptions)"
echo

# Optional permission rules. One rule per script, with its full path: no
# wildcard in the command or in the path, so a rule cannot match any other
# command. Only scripts that read their input and write reports or a new
# output directory are listed. Left out on purpose, so opencode keeps asking:
#   install-dep.sh                  downloads and installs software
#   neutralize.sh, rebuild-apk.sh   modify the decoded app, build and sign an APK
#   registry-scan.py                run through python3, not through bash
ALLOW_SCRIPTS=(
  android-reverse-engineering/check-deps.sh
  android-reverse-engineering/fingerprint.sh
  android-reverse-engineering/decompile.sh
  android-reverse-engineering/find-api-calls.sh
  android-reverse-engineering/recover-kotlin-names.sh
  android-reverse-engineering/lookup-name.sh
  android-reverse-engineering/asc-query.sh
  tracker-analysis/find-trackers.sh
  ad-analysis/find-ads.sh
  sdk-neutralizer/check-neutralize-deps.sh
  sdk-neutralizer/decode-apk.sh
  sdk-neutralizer/detect-protection.sh
  sdk-neutralizer/detect-adwrapper.sh
  sdk-neutralizer/registry-query.sh
)
SKILLS_ABS="$(cd "$DEST_BASE/skills" && pwd)"
json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

echo "Optional: to let opencode run the skills' read-only scripts without a"
echo "confirmation prompt, add these rules to your opencode.json/c (see"
echo "opencode/README.md). Each rule names one script by its full path."
echo "Not listed, so they keep asking: install-dep.sh (installs software),"
echo "neutralize.sh and rebuild-apk.sh (modify and re-sign the app), registry-scan.py."
echo '{'
echo '  "$schema": "https://opencode.ai/config.json",'
echo '  "permissions": ['
for id in "${SKILL_IDS[@]}"; do
  echo "    { \"action\": \"skill\", \"resource\": \"$id\", \"effect\": \"allow\" },"
done
for entry in "${ALLOW_SCRIPTS[@]}"; do
  [[ -f "$SKILLS_ABS/${entry%%/*}/scripts/${entry#*/}" ]] || continue
  cmd="bash $(json_escape "$SKILLS_ABS/${entry%%/*}/scripts/${entry#*/}")"
  # check-deps.sh takes no arguments; the others take the files to work on.
  [[ "${entry#*/}" == "check-deps.sh" ]] || cmd="$cmd *"
  echo "    { \"action\": \"shell\", \"resource\": \"$cmd\", \"effect\": \"allow\" },"
done
last=$((${#SKILL_IDS[@]} - 1))
for i in "${!SKILL_IDS[@]}"; do
  sep=","; [[ "$i" -eq "$last" ]] && sep=""
  echo "    { \"action\": \"read\", \"resource\": \"$(json_escape "$SKILLS_ABS/${SKILL_IDS[$i]}")/*\", \"effect\": \"allow\" }$sep"
done
echo '  ]'
echo '}'
