#!/usr/bin/env bash
# Regression tests for the opencode installer (opencode/install.sh).
#
# Self-contained: installs into a temporary directory (XDG_CONFIG_HOME and a
# scratch project), never into the real ~/.config/opencode. opencode itself is
# not needed. Run from anywhere:
#   bash tests/test-opencode-install.sh
#
# Covered:
#   I1  global and --project installs land in the right place
#   I2  every ${CLAUDE_PLUGIN_ROOT} reference is rewritten; frontmatter intact
#   I3  the source skill in the repository is not modified
#   I4  re-running is a clean reinstall (stale files are removed)
#   P1  permission rules: one per script, full path, no wildcard in the path,
#       install-dep.sh never allowed, output is valid JSON
#   M1  macOS: the installer does not depend on `sed -i`
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALL="$REPO_ROOT/opencode/install.sh"
SKILL_SRC="$REPO_ROOT/plugins/android-reverse-engineering/skills/android-reverse-engineering"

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

src_sum() { (cd "$SKILL_SRC" && find . -type f -exec cksum {} + | sort -k3); }
BEFORE="$(src_sum)"

# ---------------------------------------------------------------- I1 / I2
CFG="$WORK/cfg"
OUT="$(XDG_CONFIG_HOME="$CFG" bash "$INSTALL" 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "I1 global install exits 0" || bad "I1 global install exits 0" "rc=$rc ${OUT:0:300}"
DEST="$CFG/opencode/skills/android-reverse-engineering"
check "I1 SKILL.md installed"        test -f "$DEST/SKILL.md"
check "I1 scripts installed"         test -f "$DEST/scripts/decompile.sh"
check "I1 references installed"      test -f "$DEST/references/setup-guide.md"
check "I1 /decompile command installed" test -f "$CFG/opencode/commands/decompile.md"

if grep -rq 'CLAUDE_PLUGIN_ROOT' "$CFG/opencode"; then
  bad "I2 no CLAUDE_PLUGIN_ROOT left"
else
  ok "I2 no CLAUDE_PLUGIN_ROOT left"
fi
[[ "$(head -n 1 "$DEST/SKILL.md")" == "---" ]] \
  && ok "I2 frontmatter still starts the file" || bad "I2 frontmatter still starts the file"
check "I2 paths rewritten to relative form" grep -q '^bash scripts/check-deps\.sh' "$DEST/SKILL.md"
[[ "$(grep -c 'Paths in this document are relative' "$DEST/SKILL.md")" -eq 1 ]] \
  && ok "I2 relative-path note inserted once" || bad "I2 relative-path note inserted once"
# The note must come right after the frontmatter, not inside it.
awk '/^---[[:space:]]*$/ { n++; next } n < 2 && /Paths in this document/ { bad = 1 } END { exit bad }' "$DEST/SKILL.md" \
  && ok "I2 note is outside the frontmatter" || bad "I2 note is outside the frontmatter"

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
[[ "$n_shell" -ge 5 ]] && ok "P1 one shell rule per script ($n_shell rules)" || bad "P1 one shell rule per script" "$n_shell rules"
bad_rules=""
while IFS= read -r line; do
  res="${line#*\"resource\": \"}"; res="${res%%\", \"effect\"*}"
  path_part="${res% \*}"                    # drop the trailing argument wildcard
  case "$path_part" in
    "bash $DEST/scripts/"*.sh) ;;           # full path of the installed script
    *) bad_rules+="$res"$'\n' ;;
  esac
  case "$path_part" in *'*'*|*'?'*) bad_rules+="wildcard: $res"$'\n' ;; esac
  [[ -f "${path_part#bash }" ]] || bad_rules+="no such script: $res"$'\n'
done <<< "$SHELL_RULES"
[[ -z "$bad_rules" ]] && ok "P1 every shell rule is a full script path, no wildcard in it" \
  || bad "P1 every shell rule is a full script path, no wildcard in it" "$bad_rules"
if printf '%s\n' "$RULES" | grep -q 'install-dep'; then
  bad "P1 install-dep is never allowed"
else
  ok "P1 install-dep is never allowed"
fi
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
check "I1 --project installs into ./.opencode" test -f "$PROJ/.opencode/skills/android-reverse-engineering/SKILL.md"
check "I1 --project installs the command"      test -f "$PROJ/.opencode/commands/decompile.md"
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
[[ "$(src_sum)" == "$BEFORE" ]] && ok "I3 source skill untouched" || bad "I3 source skill untouched"

echo
echo "passed: $pass, failed: $fail"
[[ $fail -eq 0 ]]
