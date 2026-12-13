#!/usr/bin/env bash
#
# Install the plugin's skills for another coding agent. Do not run this file
# directly: use the entry point of the agent you want.
#
#   bash opencode/install.sh [--project | --dest DIR]     # opencode
#   bash cursor/install.sh   [--project | --dest DIR]     # Cursor
#
# What it installs: every directory of plugins/android-reverse-engineering/skills
# that has a SKILL.md, side by side, and (opencode only) the commands of
# opencode/command/*.md.
#
#   target     global base                 project base   commands   permission rules
#   opencode   ~/.config/opencode          ./.opencode    yes        printed (optional)
#   cursor     ~/.cursor                   ./.cursor      no         none (set in the UI)
#
# The Claude Code plugin references its files through the ${CLAUDE_PLUGIN_ROOT}
# variable, which only exists inside Claude Code plugins. The other agents
# resolve paths written in a SKILL.md relative to the directory containing that
# SKILL.md, so this script copies the skills and rewrites those references to
# relative paths: a skill's own files become scripts/..., references/...; the
# files of another skill become ../<skill>/... The skills are always installed
# together, side by side, because their scripts may call each other that way.
# The source skills in this repository are never modified.
#
# Windows (PowerShell 5.1+): tools/install-skills.ps1 does the same.
# Works with GNU and BSD userlands (Linux, macOS) and bash 3.2: no `sed -i`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SKILLS_SRC="$REPO_ROOT/plugins/android-reverse-engineering/skills"

usage() {
  cat <<'USAGE'
Usage: install.sh [--project | --dest DIR]

  (no option)   global install, for all projects
                  opencode: ~/.config/opencode      Cursor: ~/.cursor
  --project     install into the current directory only
                  opencode: ./.opencode             Cursor: ./.cursor
  --dest DIR    install into DIR instead (skills go to DIR/skills)
USAGE
}

TARGET=""
SCOPE="global"
DEST_BASE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)  [[ $# -ge 2 ]] || { echo "ERROR: --target needs a value" >&2; exit 1; }
               TARGET="$2"; shift 2 ;;
    --project) SCOPE="project"; shift ;;
    --dest)    [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --dest needs a directory" >&2; exit 1; }
               SCOPE="dest"; DEST_BASE="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *)         echo "Unknown option: $1 (supported: --project, --dest DIR)" >&2; exit 1 ;;
  esac
done

case "$TARGET" in
  opencode)
    AGENT="opencode"
    GLOBAL_BASE="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
    PROJECT_BASE=".opencode"
    COMMANDS_SRC="$REPO_ROOT/opencode/command"
    ;;
  cursor)
    AGENT="Cursor"
    GLOBAL_BASE="$HOME/.cursor"
    PROJECT_BASE=".cursor"
    COMMANDS_SRC=""
    ;;
  *)
    echo "ERROR: run opencode/install.sh or cursor/install.sh (unknown target: '${TARGET}')" >&2
    exit 1
    ;;
esac
case "$SCOPE" in
  global)  DEST_BASE="$GLOBAL_BASE" ;;
  project) DEST_BASE="$PROJECT_BASE" ;;
esac

SKILL_IDS=()
for dir in "$SKILLS_SRC"/*/; do
  [[ -f "${dir}SKILL.md" ]] || continue
  SKILL_IDS+=("$(basename "$dir")")
done
[[ ${#SKILL_IDS[@]} -gt 0 ]] || { echo "ERROR: no skill (SKILL.md) found under $SKILLS_SRC" >&2; exit 1; }

COMMAND_FILES=()
if [[ -n "$COMMANDS_SRC" ]]; then
  for file in "$COMMANDS_SRC"/*.md; do
    [[ -f "$file" ]] || continue
    COMMAND_FILES+=("$file")
  done
  [[ ${#COMMAND_FILES[@]} -gt 0 ]] || { echo "ERROR: no command template found under $COMMANDS_SRC" >&2; exit 1; }
fi

mkdir -p "$DEST_BASE/skills"
SKILLS_ABS="$(cd "$DEST_BASE/skills" && pwd)"

# Make the relative-path convention explicit for the agent, right after the
# YAML frontmatter. Same text as install-skills.ps1.
NOTE='> **Paths in this document are relative to the directory containing this SKILL.md.** Resolve `scripts/...` and `references/...` against the skill base directory before running them. A path that starts with `../<skill>/` points to another skill of the same set, installed next to this one.'

for id in "${SKILL_IDS[@]}"; do
  dest="$SKILLS_ABS/$id"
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

  note="$NOTE"
  if [[ "$TARGET" == "cursor" ]]; then
    # Cursor's documentation does not say that the agent is told where a skill
    # is installed, so the note carries the directory.
    note="$note This skill is installed in \`$dest\`."
  fi
  NOTE_TEXT="$note" awk '
    /^---[[:space:]]*$/ { n++; print; if (n == 2) { print ""; print ENVIRON["NOTE_TEXT"]; print "" } next }
    { print }
  ' "$dest/SKILL.md" > "$dest/SKILL.md.tmp" && mv "$dest/SKILL.md.tmp" "$dest/SKILL.md"

  if grep -rq 'CLAUDE_PLUGIN_ROOT' "$dest"; then
    echo "ERROR: some CLAUDE_PLUGIN_ROOT references were not rewritten:" >&2
    grep -rn 'CLAUDE_PLUGIN_ROOT' "$dest" >&2
    exit 1
  fi
  echo "Skill   installed -> $dest"

  if [[ "$TARGET" == "cursor" ]]; then
    # Cursor requires the frontmatter `name` to match the folder name.
    name="$(awk '/^---[[:space:]]*$/ { n++; next } n == 1 && /^name:/ { sub(/^name:[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); print; exit }' "$dest/SKILL.md")"
    [[ "$name" == "$id" ]] || echo "WARNING: skill '$id' has name '$name' in its frontmatter: Cursor needs the two to match" >&2
  fi
done

if [[ ${#COMMAND_FILES[@]} -gt 0 ]]; then
  mkdir -p "$DEST_BASE/commands"
  COMMANDS_ABS="$(cd "$DEST_BASE/commands" && pwd)"
  for file in "${COMMAND_FILES[@]}"; do
    cp "$file" "$COMMANDS_ABS/$(basename "$file")"
    echo "Command installed -> $COMMANDS_ABS/$(basename "$file")"
  done
fi

echo
echo "Verification:"
if [[ "$TARGET" == "opencode" ]]; then
  echo "  1. Start opencode in any project directory"
  echo "  2. Run /decompile <path-to.apk> — or just ask to decompile an APK"
  echo "     (the skills are auto-advertised via their descriptions)"
else
  echo "  1. Restart Cursor (or reload the window) and open any project"
  echo "  2. Ask to decompile an APK, or type / in the agent chat and pick"
  echo "     android-reverse-engineering (the skills are advertised via their descriptions)"
  echo
  echo "Permissions: Cursor has no allow-list file for shell commands. It asks"
  echo "before running each script; what runs without asking is set in"
  echo "Settings > Agents > Approvals & Execution. This installer changes no setting."
fi

[[ "$TARGET" == "opencode" ]] || exit 0
echo

# Optional permission rules. One rule per script, with its full path: no
# wildcard in the command or in the path, so a rule cannot match any other
# command. Only scripts that read their input and write reports or a new
# output directory are listed. Left out on purpose, so opencode keeps asking:
#   install-dep.sh                  downloads and installs software
#   neutralize.sh, rebuild-apk.sh   modify the decoded app, build and sign an APK
#   registry-scan.py                run through python3, not through bash
# A script of a skill that is not in this checkout is skipped.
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
json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

echo "Optional: to let opencode run the skills' read-only scripts without a"
echo "confirmation prompt, add these rules to your opencode.json/c (see"
echo "opencode/README.md). Each rule names one script by its full path."
echo "Not listed, so they keep asking: install-dep.sh (installs software) and"
echo "any script that modifies or re-signs an app."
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
