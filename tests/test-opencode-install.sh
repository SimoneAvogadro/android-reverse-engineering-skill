#!/usr/bin/env bash
# Regression tests for the opencode installer (opencode/install.sh).
#
# Self-contained: installs into a temporary directory (XDG_CONFIG_HOME and a
# scratch project), never into the real ~/.config/opencode. opencode itself is
# not needed. Run from anywhere:
#   bash tests/test-opencode-install.sh
#
# Covered:
#   I1  global and --project installs land in the right place: every skill
#       of the plugin, side by side, and every command
#   I2  every ${CLAUDE_PLUGIN_ROOT} reference is rewritten; frontmatter intact
#   X1  cross-skill references become ../<skill>/... and resolve to real
#       files; an installed script that calls another skill's script works
#   I3  the source skill in the repository is not modified
#   I4  re-running is a clean reinstall (stale files are removed)
#   P1  permission rules: one per script, full path, no wildcard in the path,
#       install-dep / neutralize / rebuild-apk / registry-scan never allowed,
#       output is valid JSON
#   M1  macOS: the installer does not depend on `sed -i`
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALL="$REPO_ROOT/opencode/install.sh"
SKILLS_SRC="$REPO_ROOT/plugins/android-reverse-engineering/skills"
SKILLS="ad-analysis android-reverse-engineering sdk-neutralizer tracker-analysis"
COMMANDS="decompile find-ads find-trackers neutralize"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/opencode-install-test-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

pass=0
fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [[ -n "${2:-}" ]] && printf '       %s\n' "$2"; }
check() { # check <description> <command...>
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}

src_sum() { (cd "$SKILLS_SRC" && find . -type f -not -path '*/__pycache__/*' -exec cksum {} + | sort -k3); }
BEFORE="$(src_sum)"

# ---------------------------------------------------------------- I1 / I2
CFG="$WORK/cfg"
OUT="$(XDG_CONFIG_HOME="$CFG" bash "$INSTALL" 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "I1 global install exits 0" || bad "I1 global install exits 0" "rc=$rc ${OUT:0:300}"
DEST="$CFG/opencode/skills/android-reverse-engineering"
for s in $SKILLS; do
  check "I1 skill $s installed" test -f "$CFG/opencode/skills/$s/SKILL.md"
done
[[ "$(ls "$CFG/opencode/skills" | tr '\n' ' ')" == "$SKILLS " ]] \
  && ok "I1 exactly the plugin's skills are installed" || bad "I1 exactly the plugin's skills are installed" "$(ls "$CFG/opencode/skills" | tr '\n' ' ')"
check "I1 scripts installed"         test -f "$DEST/scripts/decompile.sh"
check "I1 references installed"      test -f "$DEST/references/setup-guide.md"
check "I1 registry installed"        test -f "$CFG/opencode/skills/sdk-neutralizer/registry/_schema.json"
for c in $COMMANDS; do
  check "I1 /$c command installed" test -f "$CFG/opencode/commands/$c.md"
  check "I1 /$c command passes its arguments" grep -qF '$ARGUMENTS' "$CFG/opencode/commands/$c.md"
done
[[ -z "$(find "$CFG/opencode" -name '__pycache__')" ]] && ok "I1 no __pycache__ installed" || bad "I1 no __pycache__ installed"

if grep -rq 'CLAUDE_PLUGIN_ROOT' "$CFG/opencode"; then
  bad "I2 no CLAUDE_PLUGIN_ROOT left"
else
  ok "I2 no CLAUDE_PLUGIN_ROOT left"
fi
check "I2 paths rewritten to relative form" grep -q '^bash scripts/check-deps\.sh' "$DEST/SKILL.md"
for s in $SKILLS; do
  md="$CFG/opencode/skills/$s/SKILL.md"
  [[ "$(head -n 1 "$md")" == "---" && "$(grep -c 'Paths in this document are relative' "$md")" -eq 1 ]] \
    && ok "I2 $s: frontmatter first, note inserted once" || bad "I2 $s: frontmatter first, note inserted once"
  # The note must come right after the frontmatter, not inside it.
  awk '/^---[[:space:]]*$/ { n++; next } n < 2 && /Paths in this document/ { bad = 1 } END { exit bad }' "$md" \
    && ok "I2 $s: note is outside the frontmatter" || bad "I2 $s: note is outside the frontmatter"
done
if grep -rqF '<plugin-root>' "$CFG/opencode/skills"; then
  bad "I2 no <plugin-root> placeholder left"
else
  ok "I2 no <plugin-root> placeholder left"
fi

# ---------------------------------------------------------------- X1
check "X1 another skill's script is referenced as ../<skill>/" \
  grep -q '^bash \.\./android-reverse-engineering/scripts/decompile\.sh' "$CFG/opencode/skills/ad-analysis/SKILL.md"
check "X1 a skill's own script stays relative" \
  grep -q '^bash scripts/find-ads\.sh' "$CFG/opencode/skills/ad-analysis/SKILL.md"
missing=""
while IFS= read -r -d '' md; do
  base="$(dirname "$md")"
  while [[ ! -f "$base/SKILL.md" ]]; do base="$(dirname "$base")"; done
  while IFS= read -r ref; do
    [[ -n "$ref" ]] || continue
    ref="${ref%.}"
    case "$ref" in *'*'*) ref="$(dirname "$ref")" ;; esac
    [[ -e "$base/$ref" ]] || missing+="${md#$CFG/opencode/skills/} -> $ref"$'\n'
  done < <(grep -oE '\.\./(ad-analysis|android-reverse-engineering|sdk-neutralizer|tracker-analysis)/[A-Za-z0-9_./*-]+' "$md" | sort -u)
done < <(find "$CFG/opencode/skills" -type f -name '*.md' -print0)
[[ -z "$missing" ]] && ok "X1 every ../<skill>/ reference resolves to an installed file" \
  || bad "X1 every ../<skill>/ reference resolves to an installed file" "$missing"
# find-ads.sh runs ../../sdk-neutralizer/scripts/sdk-audit.sh on the registry.
XOUT="$(bash "$CFG/opencode/skills/ad-analysis/scripts/find-ads.sh" --list-sdks 2>&1)"; xrc=$?
if [[ $xrc -eq 2 && "$XOUT" == *INSTALL_REQUIRED:jq* ]]; then
  echo "skip - X1 installed find-ads.sh reaches the engine (jq not found)"
elif [[ $xrc -eq 0 && "$XOUT" == sdk_id* ]]; then
  ok "X1 installed find-ads.sh reaches the engine and the registry"
else
  bad "X1 installed find-ads.sh reaches the engine and the registry" "rc=$xrc ${XOUT:0:200}"
fi

# ---------------------------------------------------------------- P1
RULES="$(printf '%s\n' "$OUT" | sed -n '/^{$/,/^}$/p')"
if command -v python3 >/dev/null 2>&1; then
  printf '%s' "$RULES" | python3 -I -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null \
    && ok "P1 printed rules are valid JSON" || bad "P1 printed rules are valid JSON" "${RULES:0:300}"
else
  echo "skip - P1 JSON validity (python3 not found)"
fi
SHELL_RULES="$(printf '%s\n' "$RULES" | grep '"action": "shell"')"
n_shell="$(printf '%s\n' "$SHELL_RULES" | grep -c .)"
[[ "$n_shell" -ge 12 ]] && ok "P1 one shell rule per script ($n_shell rules)" || bad "P1 one shell rule per script" "$n_shell rules"
bad_rules=""
while IFS= read -r line; do
  res="${line#*\"resource\": \"}"; res="${res%%\", \"effect\"*}"
  path_part="${res% \*}"                    # drop the trailing argument wildcard
  case "$path_part" in
    "bash $CFG/opencode/skills/"*"/scripts/"*.sh) ;;   # full path of an installed script
    *) bad_rules+="$res"$'\n' ;;
  esac
  case "$path_part" in *'*'*|*'?'*) bad_rules+="wildcard: $res"$'\n' ;; esac
  [[ -f "${path_part#bash }" ]] || bad_rules+="no such script: $res"$'\n'
done <<< "$SHELL_RULES"
[[ -z "$bad_rules" ]] && ok "P1 every shell rule is a full script path, no wildcard in it" \
  || bad "P1 every shell rule is a full script path, no wildcard in it" "$bad_rules"
for never in install-dep neutralize.sh rebuild-apk registry-scan; do
  if printf '%s\n' "$SHELL_RULES" | grep -qF "$never"; then
    bad "P1 $never is never allowed"
  else
    ok "P1 $never is never allowed"
  fi
done
for s in $SKILLS; do
  check "P1 skill rule for $s" grep -qF "\"action\": \"skill\", \"resource\": \"$s\"" <<< "$RULES"
done
check "P1 rule for another skill's script" \
  grep -qF "\"bash $CFG/opencode/skills/tracker-analysis/scripts/find-trackers.sh *\"" <<< "$SHELL_RULES"
check "P1 check-deps rule takes no arguments" \
  grep -qF "\"bash $DEST/scripts/check-deps.sh\"" <<< "$SHELL_RULES"

# ---------------------------------------------------------------- I4
touch "$DEST/scripts/stale-file.sh"
XDG_CONFIG_HOME="$CFG" bash "$INSTALL" >/dev/null 2>&1
[[ ! -e "$DEST/scripts/stale-file.sh" ]] && ok "I4 reinstall removes stale files" || bad "I4 reinstall removes stale files"
[[ "$(grep -c 'Paths in this document are relative' "$DEST/SKILL.md")" -eq 1 ]] \
  && ok "I4 reinstall does not duplicate the note" || bad "I4 reinstall does not duplicate the note"

# ---------------------------------------------------------------- I1 project
PROJ="$WORK/proj"; mkdir -p "$PROJ"
OUT="$(cd "$PROJ" && XDG_CONFIG_HOME="$WORK/unused" bash "$INSTALL" --project 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "I1 --project install exits 0" || bad "I1 --project install exits 0" "rc=$rc ${OUT:0:300}"
for s in $SKILLS; do
  check "I1 --project installs $s into ./.opencode" test -f "$PROJ/.opencode/skills/$s/SKILL.md"
done
check "I1 --project installs the commands"     test -f "$PROJ/.opencode/commands/neutralize.md"
[[ ! -e "$WORK/unused" ]] && ok "I1 --project does not touch the global config" || bad "I1 --project does not touch the global config"
check "P1 --project rules use the absolute project path" \
  grep -qF "bash $PROJ/.opencode/skills/android-reverse-engineering/scripts/decompile.sh *" <<< "$OUT"

OUT="$(XDG_CONFIG_HOME="$WORK/unused" bash "$INSTALL" --bogus 2>&1)"; rc=$?
[[ $rc -eq 1 && ! -e "$WORK/unused" ]] && ok "I1 unknown option is refused before writing" \
  || bad "I1 unknown option is refused before writing" "rc=$rc"

# ---------------------------------------------------------------- M1
# BSD sed (macOS) does not accept GNU's `sed -i <script>`. Simulate it with a
# sed that refuses any -i option.
SHIM="$WORK/shim"; mkdir -p "$SHIM"
REAL_SED="$(command -v sed)"
cat > "$SHIM/sed" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  case "\$a" in -i*) echo "sed: -i is not portable (BSD sed)" >&2; exit 64 ;; esac
done
exec "$REAL_SED" "\$@"
EOF
chmod +x "$SHIM/sed"
OUT="$(PATH="$SHIM:$PATH" XDG_CONFIG_HOME="$WORK/cfg-bsd" bash "$INSTALL" 2>&1)"; rc=$?
if [[ $rc -eq 0 ]] && ! grep -rq 'CLAUDE_PLUGIN_ROOT' "$WORK/cfg-bsd/opencode"; then
  ok "M1 works without sed -i"
else
  bad "M1 works without sed -i" "rc=$rc ${OUT:0:300}"
fi
if grep -nE '(^|[^#[:alnum:]_-])sed[[:space:]]+-i' "$INSTALL" | grep -v '^[0-9]*:[[:space:]]*#' >/dev/null; then
  bad "M1 install.sh has no sed -i call"
else
  ok "M1 install.sh has no sed -i call"
fi
[[ -z "$(find "$WORK/cfg-bsd/opencode" -name '*.tmp')" ]] && ok "M1 no temporary files left behind" || bad "M1 no temporary files left behind"

# ---------------------------------------------------------------- I3
[[ "$(src_sum)" == "$BEFORE" ]] && ok "I3 source skills untouched" || bad "I3 source skills untouched"

echo
echo "passed: $pass, failed: $fail"
[[ $fail -eq 0 ]]
